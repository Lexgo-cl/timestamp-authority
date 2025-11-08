#!/bin/bash
# Copyright 2024 The Sigstore Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -e

# Configuration
AWS_REGION="${AWS_REGION:-us-east-1}"
AWS_ACCOUNT_ID="${AWS_ACCOUNT_ID:-$(aws sts get-caller-identity --query Account --output text)}"
ECR_REPOSITORY="${ECR_REPOSITORY:-timestamp-authority}"
IMAGE_TAG="${IMAGE_TAG:-latest}"
DOCKERFILE="${DOCKERFILE:-aws/docker/Dockerfile.ecs-alpine}"

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

# Print usage
usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Build and push Docker image to AWS ECR"
    echo ""
    echo "Options:"
    echo "  --dockerfile PATH    Dockerfile to use (default: aws/docker/Dockerfile.ecs-alpine)"
    echo "  --tag TAG           Image tag (default: latest)"
    echo "  --repository NAME   ECR repository name (default: timestamp-authority)"
    echo "  --region REGION     AWS region (default: us-east-1)"
    echo "  --account-id ID     AWS account ID (default: auto-detected)"
    echo "  --lambda            Use Lambda Dockerfile"
    echo "  --ecs               Use ECS Dockerfile (distroless)"
    echo "  --ecs-alpine        Use ECS Alpine Dockerfile (default)"
    echo "  --no-push           Build only, don't push to ECR"
    echo "  -h, --help          Show this help message"
    echo ""
    echo "Examples:"
    echo "  $0 --ecs-alpine                    # Build and push ECS Alpine image"
    echo "  $0 --lambda --tag v1.0.0           # Build and push Lambda image with tag v1.0.0"
    echo "  $0 --no-push                       # Build locally without pushing"
}

# Parse arguments
NO_PUSH=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --dockerfile)
            DOCKERFILE="$2"
            shift 2
            ;;
        --tag)
            IMAGE_TAG="$2"
            shift 2
            ;;
        --repository)
            ECR_REPOSITORY="$2"
            shift 2
            ;;
        --region)
            AWS_REGION="$2"
            shift 2
            ;;
        --account-id)
            AWS_ACCOUNT_ID="$2"
            shift 2
            ;;
        --lambda)
            DOCKERFILE="aws/docker/Dockerfile.lambda"
            shift
            ;;
        --ecs)
            DOCKERFILE="aws/docker/Dockerfile.ecs"
            shift
            ;;
        --ecs-alpine)
            DOCKERFILE="aws/docker/Dockerfile.ecs-alpine"
            shift
            ;;
        --no-push)
            NO_PUSH=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

# Validate
if [ -z "$AWS_ACCOUNT_ID" ]; then
    log_warn "Could not detect AWS account ID. Please set AWS_ACCOUNT_ID or use --account-id"
    exit 1
fi

# Derived variables
ECR_URI="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
FULL_IMAGE_NAME="${ECR_URI}/${ECR_REPOSITORY}:${IMAGE_TAG}"

log_info "Build Configuration:"
echo "  Dockerfile:   $DOCKERFILE"
echo "  Repository:   $ECR_REPOSITORY"
echo "  Tag:          $IMAGE_TAG"
echo "  Region:       $AWS_REGION"
echo "  Account ID:   $AWS_ACCOUNT_ID"
echo "  Full URI:     $FULL_IMAGE_NAME"
echo ""

# Check if we're in the right directory
if [ ! -f "go.mod" ]; then
    echo "Error: Must be run from the repository root"
    exit 1
fi

# Check if Dockerfile exists
if [ ! -f "$DOCKERFILE" ]; then
    echo "Error: Dockerfile not found at $DOCKERFILE"
    exit 1
fi

# Build the image
log_info "Building Docker image..."
docker build \
    -f "$DOCKERFILE" \
    -t "${ECR_REPOSITORY}:${IMAGE_TAG}" \
    -t "$FULL_IMAGE_NAME" \
    --build-arg SERVER_LDFLAGS="-X main.Version=${IMAGE_TAG}" \
    .

log_info "Build complete: ${ECR_REPOSITORY}:${IMAGE_TAG}"

if [ "$NO_PUSH" = true ]; then
    log_info "Skipping push to ECR (--no-push specified)"
    exit 0
fi

# Create ECR repository if it doesn't exist
log_info "Checking ECR repository..."
if ! aws ecr describe-repositories --repository-names "$ECR_REPOSITORY" --region "$AWS_REGION" >/dev/null 2>&1; then
    log_info "Creating ECR repository: $ECR_REPOSITORY"
    aws ecr create-repository \
        --repository-name "$ECR_REPOSITORY" \
        --region "$AWS_REGION" \
        --image-scanning-configuration scanOnPush=true \
        --encryption-configuration encryptionType=AES256
fi

# Login to ECR
log_info "Logging in to ECR..."
aws ecr get-login-password --region "$AWS_REGION" | \
    docker login --username AWS --password-stdin "$ECR_URI"

# Push the image
log_info "Pushing image to ECR..."
docker push "$FULL_IMAGE_NAME"

# Tag as latest if not already
if [ "$IMAGE_TAG" != "latest" ]; then
    log_info "Tagging as latest..."
    LATEST_IMAGE_NAME="${ECR_URI}/${ECR_REPOSITORY}:latest"
    docker tag "$FULL_IMAGE_NAME" "$LATEST_IMAGE_NAME"
    docker push "$LATEST_IMAGE_NAME"
fi

log_info "Successfully pushed image to ECR"
echo ""
log_info "Image URI: $FULL_IMAGE_NAME"
echo ""
log_info "To use this image:"
echo "  Terraform: container_image_uri = \"$FULL_IMAGE_NAME\""
echo "  Docker:    docker pull $FULL_IMAGE_NAME"
