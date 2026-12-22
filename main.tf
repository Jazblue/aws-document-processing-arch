terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

variable "aws_region" {
  description = "AWS region for the document processing stack"
  type        = string
  default     = "us-east-1"
}

provider "aws" {
  region = "us-east-1"
}

resource "random_id" "suffix" {
  byte_length = 4
}

# S3 Buckets for PDF storage
resource "aws_s3_bucket" "doc_input" {
  bucket = "doc-input-${random_id.suffix.hex}"
  acl    = "private"
  versioning {
    enabled = true
  }
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }
  lifecycle_rule {
    enabled = true
    expiration = 30
  }
}

resource "aws_s3_bucket" "doc_output" {
  bucket = "doc-output-${random_id.suffix.hex}"
  acl    = "private"
  versioning {
    enabled = true
  }
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }
}

# Cognito User Pool for authentication
resource "aws_cognito_user_pool" "docs_pool" {
  name = "docs-pool-${random_id.suffix.hex}"
  auto_verification {
    email_subject = "Your Document Processing Account Verification Code"
    email_message = "Your verification code is {code}."
    sms_message = "Your verification code is {code}."
    email_enabled = true
    sms_enabled = false
  }
}

resource "aws_cognito_user_pool_client" "docs_client" {
  user_pool_id = aws_cognito_user_pool.docs_pool.id
  name         = "docs-client-${random_id.suffix.hex}"
  explicit_auth_flows = ["ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH", "ALLOW_USER_PASSWORD_AUTH"]
  generate_secret = true
}

# API Gateway with Cognito authorizer
resource "aws_api_gateway_authorizer" "cognito" {
  name               = "cognito-authorizer-${random_id.suffix.hex}"
  type               = "COGNITO_USER_POOLS"
  identity_source    = "$request.header.Authorization"
  provider_arns = [
    "arn:aws:apigateway:us-east-1:cognito-userpool::/userpools/${aws_cognito_user_pool.docs_pool.id}/providers/Server"
  ]
}

resource "aws_api_gateway_rest_api" "docs_api" {
  name          = "docs-api-${random_id.suffix.hex}"
  description   = "Document Processing SaaS API"
  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

resource "aws_api_gateway_resource" "upload" {
  rest_api_id   = aws_api_gateway_rest_api.docs_api.id
  parent_id     = aws_api_gateway_rest_api.docs_api.root_resource_id
  path_part     = "upload"
}

resource "aws_api_gateway_method" "upload" {
  rest_api_id   = aws_api_gateway_rest_api.docs_api.id
  resource_id   = aws_api_gateway_resource.upload.id
  http_method   = "POST"
  authorization = "COGNITO_USER_POOLS"
  authorizer_id = aws_api_gateway_authorizer.cognito.id
}

resource "aws_api_gateway_integration" "upload" {
  rest_api_id = aws_api_gateway_rest_api.docs_api.id
  resource_id = aws_api_gateway_resource.upload.id
  http_method = aws_api_gateway_method.upload.http_method
  type        = "AWS_PROXY"
  integration_http_method = "POST"
  uri = aws_lambda_function.lambda_upload.invoke_arn
}

# Lambda function for processing
resource "aws_lambda_function" "lambda_upload" {
  filename         = "lambda_upload.zip"
  function_name    = "lambda-upload-${random_id.suffix.hex}"
  role             = aws_iam_role.lambda_role.arn
  handler          = "index.handler"
  runtime          = "python3.11"
  timeout          = 30
  memory_size      = 256

  environment {
    variables = {
      DOC_INPUT_BUCKET = aws_s3_bucket.doc_input.id
      DOC_OUTPUT_BUCKET = aws_s3_bucket.doc_output.id
      COGNITO_POOL_ID    = aws_cognito_user_pool.docs_pool.id
    }
  }
}

resource "aws_iam_role" "lambda_role" {
  name = "lambda-role-${random_id.suffix.hex}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_policy_attachment" "lambda_basic" {
  name       = "lambda-basic-${random_id.suffix.hex}"
  roles      = [aws_iam_role.lambda_role.name]
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# S3 event notification to trigger Lambda
resource "aws_s3_bucket_notification" "notify_lambda" {
  bucket = aws_s3_bucket.doc_input.id

  lambda_functions = [
    {
      lambda_function_arn = aws_lambda_function.lambda_upload.arn
      events              = ["s3:ObjectCreated:*"]
    }
  ]
}

# DynamoDB table for document metadata
resource "aws_dynamodb_table" "documents" {
  name         = "Documents-${random_id.suffix.hex}"
  billing_mode = "PAY_PER_REQUEST"
  attribute {
    name = "documentId"
    type = "S"
  }
}

# Textract integration (via Lambda environment variables)
resource "aws_lambda_function" "lambda_process" {
  filename         = "lambda_process.zip"
  function_name    = "lambda-process-${random_id.suffix.hex}"
  role             = aws_iam_role.lambda_role.arn
  handler          = "index.handler"
  runtime          = "python3.11"
  timeout          = 60
  memory_size      = 512

  environment {
    variables = {
      DOC_INPUT_BUCKET = aws_s3_bucket.doc_input.id
      DOC_OUTPUT_BUCKET = aws_s3_bucket.doc_output.id
      DOCUMENTS_TABLE    = aws_dynamodb_table.documents.name
      COGNITO_POOL_ID    = aws_cognito_user_pool.docs_pool.id
    }
  }
}

# S3 event for processing
resource "aws_s3_bucket_notification" "notify_process" {
  bucket = aws_s3_bucket.doc_input.id

  lambda_functions = [
    {
      lambda_function_arn = aws_lambda_function.lambda_process.arn
      events              = ["s3:ObjectCreated:*"]
    }
  ]
}

# Outputs
output "cognito_user_pool_id" {
  value = aws_cognito_user_pool.docs_pool.id
}

output "cognito_user_pool_client_id" {
  value = aws_cognito_user_pool_client.docs_client.id
}

output "api_gateway_url" {
  value = "https://${aws_api_gateway_rest_api.docs_api.id}.execute-api.${var.aws_region}.amazonaws.com/Prod/upload"
}

output "dynamodb_table_name" {
  value = aws_dynamodb_table.documents.name
}