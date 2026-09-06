# AWS Document‑Processing SaaS Architecture

**Author**: Senior AWS Solutions Architect  
**Purpose**: Production‑ready design for a document‑processing SaaS that accepts PDF uploads, authenticates users, processes documents with AI, stores results, provides a web dashboard, and handles failures.

---

## Architecture Overview

![Architecture Diagram](diagram.svg)

*Diagram generated with Mermaid (see `diagram.svg`)*

### Core Services

| Service | Role |
|---------|------|
| **Amazon Cognito** | User sign‑up, sign‑in, authentication, and authorization tokens |
| **Amazon API Gateway** | Secure REST endpoints for upload, status, and results |
| **Amazon S3** | Raw PDF uploads (`doc‑input`) and processed outputs (`doc‑output`); versioning & encryption enabled |
| **AWS Lambda** | Stateless compute; triggered by S3 events or API calls; invokes Textract / SageMaker |
| **Amazon Textract** (or SageMaker) | AI‑based document data extraction (tables, key‑value pairs, OCR) |
| **Amazon DynamoDB** | Document metadata, processing status, and final JSON results |
| **Amazon CloudFront** | Global CDN for static assets and API edge caching |
| **AWS WAF** | DDoS protection and rate‑based rules |
| **Amazon DynamoDB Global Tables** (optional) | Cross‑region replication for DR |
| **Amazon Route 53** | DNS failover and latency‑based routing |

### Data Flow

1. **User signs up / logs in** → Cognito issues JWT/ID token.  
2. **User uploads PDF** → Browser uploads directly to `doc‑input` bucket via pre‑signed URL (S3 POST).  
3. **S3 PUT event** triggers **Lambda**.  
4. **Lambda validates token** using Cognito authorizer; returns 401 if invalid.  
5. **Lambda calls Textract** (or SageMaker endpoint) on the PDF.  
6. **Lambda stores metadata & extracted JSON** in DynamoDB (`Documents` table).  
7. **Lambda writes processed output** to `doc‑output` bucket (optional).  
8. **Front‑end polls** `GET /status/{id}` (or receives via WebSocket/EventBridge) for processing status.  
9. **Dashboard renders** results from DynamoDB, served via CloudFront.

### IAM (Least‑Privilege)

- **Cognito Authenticated Role**: `s3:GetObject` on `doc-input/*`; `s3:PutObject` on `doc-output/*`; `dynamodb:PutItem/UpdateItem` on `Documents` table.  
- **Lambda Execution Role**: explicit `s3:GetObject/PutObject` on specific buckets; `textract:DetectDocumentText` / `AnalyzeDocument`; `dynamodb:*` on the `Documents` table; `logs:*` for CloudWatch.  
- **API Gateway**: Cognito User Pools authorizer only.  
- **S3 Bucket Policy**: denies public ACLs; enforces `s3:SecureTransport`; allows only the Lambda role and the app domain.  
- **DynamoDB Table Policy**: allows only the Lambda role and the API Gateway IAM role.

### Estimated Monthly Cost (US‑East‑1, 1 k new users/mo, 5 MB avg PDF)

| Service | Monthly Cost |
|---------|--------------|
| S3 Storage + Requests | $0.14 |
| CloudFront Data Transfer | $0.43 |
| Cognito MAU | $0.01 |
| API Gateway | $0.05 |
| Lambda invocations | $0.30 |
| Textract (10 k pages) | $0.06 |
| DynamoDB (25 GB, 5 k writes/10 k reads) | $7.50 |
| WAF + GuardDuty | $22.50 |
| **Total** | **≈ $30 / month** |

*Note*: Costs scale linearly with volume; budget alerts recommended.

### Disaster‑Recovery Strategy

| Failure Mode | DR Action | RTO | RPO |
|--------------|-----------|-----|-----|
| Region outage | Cross‑region replica (S3, DynamoDB Global Tables, CloudFront) + Route 53 latency‑based routing | < 15 min | < 5 min (eventual consistency) |
| Data corruption / delete | S3 Versioning + Object Lock; DynamoDB point‑in‑time recovery (35 day window) | < 1 h | Near‑zero |
| Lambda/API outage | Provisioned concurrency + SQS‑triggered retries | < 5 min | Same as last successful run |
| Model drift | Model versioning; fallback to Textract pipeline | N/A | N/A |

Run a full failover drill quarterly.

### Known Weaknesses (5)

1. **Textract / SageMaker cost scaling** – per‑page pricing can explode under high volume.  
   *Mitigation*: user quotas, SQS batch processing, budget alerts.

2. **Lambda 15‑minute timeout** – large PDFs may exceed the limit.  
   *Mitigation*: Step Functions + Fargate, or pre‑split PDFs.

3. **API Gateway single point of failure** – DDoS or mis‑configured WAF can throttle all traffic.  
   *Mitigation*: CloudFront in front of API Gateway, regional endpoints, circuit‑breaker patterns.

4. **IAM over‑privilege across tenants** – shared buckets/tables risk cross‑tenant data leakage.  
   *Mitigation*: tenant‑specific prefixes, resource‑based policies with `aws:username` conditions, SCPs.

5. **No built‑in AI output quality validation** – raw Textract JSON stored, no confidence scoring or human‑in‑the‑loop.  
   *Mitigation*: add Step Functions “Review” state routing low‑confidence extractions to Ground Truth or manual UI; store `confidenceScore` in DynamoDB.

---

## Getting Started

1. **Clone the repo**
   ```bash
   git clone https://github.com/your-username/aws-document-processing-arch.git
   cd aws-document-processing-arch
   ```

2. **Deploy the infrastructure** (using SAM or CDK):
   ```bash
   sam build
   sam deploy --guided
   ```
   *or*
   ```bash
   cdk synth
   cdk deploy
   ```

3. **Configure Cognito** – create a User Pool, add an app client, and set the domain.

4. **Upload a PDF** – use the pre‑signed URL generated by the `/upload` endpoint.

5. **Monitor** – CloudWatch logs, metrics, and budget alarms are automatically created.

---

## License

MIT License – feel free to adapt for your own SaaS product.