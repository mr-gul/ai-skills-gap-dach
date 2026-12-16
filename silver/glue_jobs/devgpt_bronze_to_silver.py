import json
import csv
import re
import boto3
import io

def get_topic(prompt):
    if not prompt: return 'Other'
    prompt_lower = prompt.lower()
    if re.search(r'react|next\.js', prompt_lower): return 'React/NextJS'
    if re.search(r'llm|rag|langchain|openai|chatgpt', prompt_lower): return 'LLM/GenAI'
    if re.search(r'kubernetes|docker|terraform|aws', prompt_lower): return 'DevOps'
    return 'Other'

def run_etl():
    s3_client = boto3.client('s3')
    bucket = 'dldw-s3-team-amg'
    bronze_prefix = 'raw/devgpt/'
    silver_key = 'silver/devgpt_prompts/silver_devgpt_prompts.csv'
    
    seen_records = set()
    output_buffer = io.StringIO()
    writer = csv.writer(output_buffer)
    writer.writerow(['source_type', 'source_url', 'chatgpt_url', 'activity_date', 'topic', 'prompt'])
    
    paginator = s3_client.get_paginator('list_objects_v2')
    pages = paginator.paginate(Bucket=bucket, Prefix=bronze_prefix)
    
    for page in pages:
        for obj in page.get('Contents', []):
            file_key = obj['Key']
            if not file_key.endswith('.json'):
                continue
                
            print(f"Processing S3 object: {file_key}")
            
            response = s3_client.get_object(Bucket=bucket, Key=file_key)
            file_content = response['Body'].read().decode('utf-8')
            
            try:
                data = json.loads(file_content)
            except json.JSONDecodeError:
                print(f"Skipping {file_key} - Invalid JSON")
                continue
                
            # FIX: Properly target the "Sources" array inside the root JSON object
            items = []
            if isinstance(data, dict):
                if 'Sources' in data:
                    items = data['Sources']
                else:
                    # Fallback just in case some snapshots lack the 'Sources' key
                    for v in data.values():
                        if isinstance(v, list): items.extend(v)
                        elif isinstance(v, dict): items.append(v)
            elif isinstance(data, list):
                items = data
            else:
                continue
                
            for item in items:
                if not isinstance(item, dict): continue
                    
                activity_date = item.get('CreatedAt') or item.get('AuthorAt') or item.get('DateOfConversation') or ''
                source_url = item.get('URL', '')
                source_type = item.get('Type', 'Unknown')
                
                for share in item.get('ChatgptSharing', []):
                    # Ensure status code evaluates correctly regardless of integer/string format
                    if not isinstance(share, dict) or str(share.get('Status')) != '200': 
                        continue
                        
                    chatgpt_url = share.get('URL', '')
                    
                    for conv in share.get('Conversations', []):
                        if not isinstance(conv, dict): continue
                        
                        prompt = conv.get('Prompt', '')
                        if not prompt.strip(): continue
                        
                        clean_prompt = prompt.replace('\n', ' ').replace('\r', '')
                        record_signature = (source_url, chatgpt_url, clean_prompt)
                        
                        if record_signature in seen_records: continue
                        seen_records.add(record_signature)
                        
                        topic = get_topic(prompt)
                        writer.writerow([source_type, source_url, chatgpt_url, activity_date, topic, clean_prompt])

    print(f"Total unique prompts successfully extracted: {len(seen_records)}")
    
    print("Uploading transformed CSV to Silver layer...")
    s3_client.put_object(
        Bucket=bucket,
        Key=silver_key,
        Body=output_buffer.getvalue().encode('utf-8')
    )
    print("ETL Job Complete.")

if __name__ == '__main__':
    run_etl()