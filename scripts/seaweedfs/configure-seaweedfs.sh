#!/bin/bash

source ../common/utils.sh
echo "Configuring SeaweedFS..."

ask "ENABLE_SEAWEEDFS_TEST_USERS" "Enable admin and read-only S3 users for testing? Not required if SeaweedFS integration in the IAM building block is later installed. (yes/no)" "no" is_yes_no

SEAWEEDFS_ADMIN_USER_PASSWORD=$(openssl rand -base64 12)
SEAWEEDFS_READONLY_USER_PASSWORD=$(openssl rand -base64 12)
add_to_state_file "SEAWEEDFS_ADMIN_USER_PASSWORD" "$SEAWEEDFS_ADMIN_USER_PASSWORD"
add_to_state_file "SEAWEEDFS_READONLY_USER_PASSWORD" "$SEAWEEDFS_READONLY_USER_PASSWORD"
echo "Generated random SeaweedFS admin console user passwords and stored them in ~/.eoepca/state."

gomplate  -f "$TEMPLATE_PATH" -o "$OUTPUT_PATH" --datasource annotations="$GOMPLATE_DATASOURCE_ANNOTATIONS"

echo "✅ Configuration files generated:"
echo "- generated-values.yaml"
