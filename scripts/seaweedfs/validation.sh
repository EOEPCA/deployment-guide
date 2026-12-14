#!/bin/bash
source ../common/utils.sh
source ../common/validation-utils.sh
set -eo pipefail

check_pods_running "seaweedfs" "app.kubernetes.io/name=seaweedfs" 7
check_pods_running "seaweedfs" "app.kubernetes.io/name=seaweedfs-operator" 1

check_service_exists "seaweedfs" "seaweed-admin"
check_service_exists "seaweedfs" "seaweed-filer"
check_service_exists "seaweedfs" "seaweed-s3"
check_service_exists "seaweedfs" "seaweed-master"
check_service_exists "seaweedfs" "seaweedfs-operator"

check_url_status_code "$HTTP_SCHEME://s3.$INGRESS_HOST" "403"
check_url_status_code "$HTTP_SCHEME://seaweedfs-admin.$INGRESS_HOST/login" "200"


echo "Performing SeaweedFS functionality tests with awscli..."

if ! command -v aws &>/dev/null; then
    echo "`aws` command could not be found. Please install the AWS CLI to proceed."
    echo "Run `pipx install awscli` or Refer to https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html ."
    exit 0
fi

if [[ "${ENABLE_SEAWEEDFS_TEST_USERS:-no}" != "yes" || -z "${SEAWEEDFS_ADMIN_USER_PASSWORD:-}" ]]; then
    echo "SeaweedFS test users not enabled - not running tests against SeaweedFS APIs."
    exit 0
fi

S3_ENDPOINT="${HTTP_SCHEME}://s3.${INGRESS_HOST}"
AWS_DEFAULT_REGION="local"
AWS_PAGER=""
export AWS_DEFAULT_REGION AWS_PAGER

AWS_ADMIN_ACCESS_KEY_ID=$(kubectl get secret -n seaweedfs s3-admin-key -o jsonpath='{.data.accessKey}' | base64 -d) 
AWS_ADMIN_SECRET_ACCESS_KEY=$(kubectl get secret -n seaweedfs s3-admin-key -o jsonpath='{.data.secretKey}' | base64 -d) 
export AWS_ACCESS_KEY_ID=${AWS_ADMIN_ACCESS_KEY_ID}
export AWS_SECRET_ACCESS_KEY=${AWS_ADMIN_SECRET_ACCESS_KEY}

TEST_USER="seaweedfs-validation-$(date +%s)-$RANDOM"
BUCKET_NAME="seaweedfs-validation-$(date +%s)-$RANDOM"
TEST_FILE_NAME="seaweedfs-validation-testfile.txt"
TEST_DIR=$(mktemp -d)
TEST_FILE="$TEST_DIR/$TEST_FILE_NAME"
ACCESS_KEY_ID=""
POLICY_NAME="SeaweedFSValidationPolicy-$TEST_USER"
POLICY_ARN=""
USER_CREATED=false
ACCESS_KEY_CREATED=false
POLICY_CREATED=false
POLICY_ATTACHED=false
BUCKET_CREATED=false

cleanup() {
    local exit_status=$?
    local cleanup_failed=false
    trap - EXIT

    export AWS_ACCESS_KEY_ID=${AWS_ADMIN_ACCESS_KEY_ID}
    export AWS_SECRET_ACCESS_KEY=${AWS_ADMIN_SECRET_ACCESS_KEY}

    if [[ "$BUCKET_CREATED" == true ]]; then
        if aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 rm "s3://$BUCKET_NAME" --recursive; then
            aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 rb "s3://$BUCKET_NAME" || cleanup_failed=true
        else
            echo "Failed to clean up bucket '$BUCKET_NAME'." >&2
            cleanup_failed=true
        fi
    fi

    if [[ "$USER_CREATED" == true ]]; then
        if [[ "$POLICY_CREATED" == true ]]; then
            if [[ "$POLICY_ATTACHED" == true ]]; then
                aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam detach-user-policy \
                    --user-name "$TEST_USER" --policy-arn "$POLICY_ARN" || cleanup_failed=true
            fi
            aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam delete-policy \
                --policy-arn "$POLICY_ARN" || cleanup_failed=true
        fi
        if [[ "$ACCESS_KEY_CREATED" == true ]]; then
            aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam delete-access-key \
                --user-name "$TEST_USER" --access-key-id "$ACCESS_KEY_ID" || cleanup_failed=true
        fi
        aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam delete-user \
            --user-name "$TEST_USER" || cleanup_failed=true
    fi

    rm -rf "$TEST_DIR"

    if [[ "$cleanup_failed" == true ]]; then
        echo "One or more SeaweedFS validation resources could not be cleaned up." >&2
        [[ "$exit_status" -ne 0 ]] || exit_status=1
    fi
    exit "$exit_status"
}
trap cleanup EXIT

echo
echo "Checking the SeaweedFS admin credentials with STS..."
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl sts get-caller-identity

echo
echo "Creating S3 user: $TEST_USER"
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam create-user --user-name "$TEST_USER"
USER_CREATED=true

echo
echo "Granting the temporary user S3 access..."
POLICY_ARN=$(aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam create-policy \
    --policy-name "$POLICY_NAME" \
    --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:ListAllMyBuckets","s3:CreateBucket","s3:ListBucket","s3:PutObject","s3:GetObject","s3:DeleteObject","s3:DeleteBucket"],"Resource":"*"}]}' \
    --query 'Policy.Arn' \
    --output text)
POLICY_CREATED=true
if [[ -z "$POLICY_ARN" || "$POLICY_ARN" == "None" ]]; then
    echo "Failed to obtain the ARN for the managed policy." >&2
    exit 1
fi
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam attach-user-policy \
    --user-name "$TEST_USER" \
    --policy-arn "$POLICY_ARN"
POLICY_ATTACHED=true

echo
echo "Creating credentials for $TEST_USER..."
ACCESS_KEY_RESPONSE=$(aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl iam create-access-key \
    --user-name "$TEST_USER" \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' \
    --output text)
read -r ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY <<< "$ACCESS_KEY_RESPONSE"
if [[ -z "$ACCESS_KEY_ID" || -z "$AWS_SECRET_ACCESS_KEY" ]]; then
    echo "Failed to obtain an access key and secret for $TEST_USER." >&2
    exit 1
fi
ACCESS_KEY_CREATED=true
export AWS_ACCESS_KEY_ID="$ACCESS_KEY_ID"
export AWS_SECRET_ACCESS_KEY

echo
echo "Checking the new credentials with STS..."
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl sts get-caller-identity

echo "This is a test file for SeaweedFS validation." > "$TEST_FILE"

echo
echo "Creating bucket: $BUCKET_NAME"
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 mb "s3://$BUCKET_NAME"
BUCKET_CREATED=true

echo
echo "Uploading test file to bucket: $BUCKET_NAME"
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 cp "$TEST_FILE" "s3://$BUCKET_NAME/$TEST_FILE_NAME"

echo
echo "Listing objects in bucket: $BUCKET_NAME"
if ! aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 ls "s3://$BUCKET_NAME/" | grep -F "$TEST_FILE_NAME"; then
    echo "The uploaded test file was not listed in the bucket." >&2
    exit 1
fi

echo
echo "Deleting test file from bucket: $BUCKET_NAME"
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 rm "s3://$BUCKET_NAME/$TEST_FILE_NAME"

echo
echo "Deleting bucket: $BUCKET_NAME"
aws --endpoint-url "$S3_ENDPOINT" --no-verify-ssl s3 rb "s3://$BUCKET_NAME"
BUCKET_CREATED=false

echo
echo "SeaweedFS functionality tests (awscli) completed successfully."
