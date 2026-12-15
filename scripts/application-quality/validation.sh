#!/bin/bash

source ../common/utils.sh
source ../common/validation-utils.sh
source ~/.eoepca/state

check_pods_running "application-quality" "app.kubernetes.io/component=api" 1
check_pods_running "application-quality" "app=application-quality-db" 1
check_pods_running "application-quality" "app.kubernetes.io/component=web" 1

check_service_exists "application-quality" "application-quality-api"
check_service_exists "application-quality" "application-quality-db"
check_service_exists "application-quality" "application-quality-web"

AQ_URL="${APP_QUALITY_CLI_URL:-${HTTP_SCHEME}://${APP_QUALITY_PUBLIC_HOST}}"
check_url_status_code "${AQ_URL}" "200"

TOOL_COUNT=$(curl -fsS "${AQ_URL}/api/tools/" | jq 'length')
if [ "${TOOL_COUNT:-0}" -gt 0 ]; then
    echo "✅ The API lists ${TOOL_COUNT} analysis tools."
else
    echo "❌ The API catalogue could not be verified. Check the API initialisation logs."
    exit 1
fi

if [ "${APP_QUALITY_ENABLE_SONARQUBE:-false}" = "true" ]; then
    check_pods_running "application-quality-sonarqube" "app.kubernetes.io/name=postgresql" 1
    check_service_exists "application-quality-sonarqube" "application-quality-sonarqube-db"
    check_service_exists "application-quality-sonarqube" "application-quality-sonarqube-sonarqube"

    if [ "${INGRESS_CLASS:-}" = "apisix" ]; then
        kubectl get apisixroute application-quality-sonarqube-route -n application-quality-sonarqube
        check_url_status_code "${AQ_URL}/sonarqube" "200"
    fi
fi

echo
echo "All resources in application-quality namespace:"
kubectl get all -n application-quality

if [ "${APP_QUALITY_ENABLE_SONARQUBE:-false}" = "true" ]; then
    echo
    echo "All resources in application-quality-sonarqube namespace:"
    kubectl get all -n application-quality-sonarqube
fi
