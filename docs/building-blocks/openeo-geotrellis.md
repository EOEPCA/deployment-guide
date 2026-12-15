# Processing - OpenEO Engine Deployment Guide

openEO GeoTrellis processes Earth observation data with Apache Spark. This guide deploys the API backend, Spark Operator and ZooKeeper, then demonstrates processing through the API and Python client.

---

## Prerequisites

Before deploying, ensure your environment meets the following requirements:

|Component|Requirement|Documentation Link|
|---|---|---|
|Kubernetes|Cluster (tested on v1.32)|[Installation Guide](../prerequisites/kubernetes.md)|
|Helm|Version 3.5 or newer|[Installation Guide](https://helm.sh/docs/intro/install/)|
|kubectl|Configured for cluster access|[Installation Guide](https://kubernetes.io/docs/tasks/tools/)|
|Ingress|Properly installed|[Installation Guide](../prerequisites/ingress/overview.md)|
|Cert Manager|Required only when enabling certificate management|[Installation Guide](../prerequisites/tls.md)|
|OIDC Provider|Optional (if enabling OIDC)|[Installation Guide](./iam/main-iam.md)|

**Clone the Deployment Guide Repository:**

```bash
git clone https://github.com/EOEPCA/deployment-guide
cd deployment-guide/scripts/processing/openeo
```

**Validate your environment:**

Run the validation script to ensure all prerequisites are met:

```bash
bash check-prerequisites.sh
```

---

## Deployment Steps

### 1. Run the Configuration Script

```bash
bash configure-openeo.sh
```

First time running a script? [EOEPCA+ State](../prerequisites/state.md) covers the shared setup questions asked before this one.

During this process, you'll be prompted for:

- **`OPENEO_ENABLE_OIDC`**: Whether to enable OIDC authentication (yes/no). Default: `yes`
- **`OPENEO_CLIENT_ID`**: Client ID for OpenEO clients (only if OIDC is enabled)

!!! note "Authentication"
    If OIDC is disabled, the deployment accepts any username with a password formed by appending `123` (for example, `testuser`/`testuser123`). Use this mode only for testing.

### 2. Deploying openEO Geotrellis

openEO Geotrellis provides the API that connects users to EO cloud back-ends. It runs on Apache Spark and requires both the Spark Operator and ZooKeeper to function.

#### Step 1: Install Spark Operator

Deploy the Kubeflow Spark Operator to manage Spark jobs within your Kubernetes cluster:

```bash
helm upgrade -i openeo-geotrellis-sparkoperator spark-operator \
    --repo https://kubeflow.github.io/spark-operator \
    --version 2.3.0 \
    --namespace openeo-geotrellis \
    --create-namespace \
    --values sparkoperator/generated-values.yaml \
    --wait --timeout 5m
```

Refer to the [values.yaml](https://github.com/kubeflow/spark-operator/blob/master/charts/spark-operator-chart/values.yaml) for additional configuration options.

#### Step 2: Install ZooKeeper

Deploy Apache ZooKeeper, which is required for internal coordination:

```bash
helm upgrade -i openeo-geotrellis-zookeeper \
    oci://registry-1.docker.io/bitnamicharts/zookeeper \
    --version 11.1.6 \
    --namespace openeo-geotrellis \
    --values zookeeper/generated-values.yaml \
    --wait --timeout 5m
```

For full configuration details, see the [values.yaml](https://github.com/bitnami/charts/blob/main/bitnami/zookeeper/values.yaml).

#### Step 3: Deploy openEO Geotrellis Using Helm

The preceding commands wait for the Spark Operator controller and admission webhook, and for ZooKeeper. Both must be ready before deploying the backend.

Version `1.6.0` is the earliest SparkApplication chart published in the replacement GHCR repository. The backend image remains pinned to `20260428-666`.

```bash
helm upgrade -i openeo-geotrellis-openeo oci://ghcr.io/open-eo/charts/sparkapplication \
    --version 1.6.0 \
    --namespace openeo-geotrellis \
    --create-namespace \
    --values openeo-geotrellis/generated-values.yaml
```

Deploy ingress:

```bash
kubectl apply -f openeo-geotrellis/generated-ingress.yaml
```

#### Step 4: Create the Batch Jobs RBAC

openEO Geotrellis submits each batch (async) job as its own `SparkApplication`, run under a dedicated `batch-jobs` service account. The API driver uses the `openeo` service account. Apply the manifest in the deployment namespace:

```bash
kubectl apply -f openeo-geotrellis/batch-jobs-rbac.yaml
```

#### Step 5: Create a Keycloak Client (Only if OIDC is enabled)

!!! note
    This step is only required if you enabled OIDC authentication during the configuration step. If you chose basic authentication, skip to the Validation section.

??? note "Create a Keycloak Client"

    openEO's service discovery endpoint publishes the identity providers a client can use, including OIDC client details - a public client for PKCE flows (Authorization/Device Code), so openEO clients (e.g. the web editor) don't need to register their own.

    Inside the `generated-values.yaml` (when OIDC is enabled) you'll find the following configuration:

    ```python
    oidc_providers = [
      OidcProvider(
        id="eoepca",
        title="EOEPCA",
        issuer="${OIDC_ISSUER_URL}",
        scopes=["openid", "profile", "email"],
        default_clients=[
          {
            "id": "${OPENEO_CLIENT_ID}",
            "grant_types": [
              "authorization_code+pkce",
              "urn:ietf:params:oauth:grant-type:device_code+pkce",
              "refresh_token",
            ],
            "redirect_urls": ["https://openeo.$INGRESS_HOST","https://editor.openeo.org"],
          }
        ],
      ),
      #...
    ]
    ```

    ```bash
    kubectl apply -f openeo-geotrellis/generated-iam.yaml
    kubectl wait --for=condition=Ready client.openidclient.keycloak.m.crossplane.io/${OPENEO_CLIENT_ID} -n iam-management --timeout=60s
    ```
---

## Validation

After deploying the OpenEO Engine components, perform the following checks to verify that the system is working as expected.

> **Prefer a notebook?**<br>
> See the [Demonstration Notebook](#notebook) section below. A [Tutorial](#tutorial) is also available.

### 1. Automated Validation

```bash
bash validation.sh
```

This script verifies that:

- All required pods in the `openeo-geotrellis` namespace are running
- Ingress endpoints return an HTTP 200 status code
- The batch job service account exists

### 2. Manual Validation

To easily run these commands, we recommend first setting `${INGRESS_HOST}` in your environment:

```bash
source ~/.eoepca/state
```

Use the following commands to interact directly with the APIs:

#### 2.1. Check API Metadata

```bash
curl -L ${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/ | jq .
```

_Expected output:_ A JSON object containing `api_version`, `backend_version`, `endpoints`, etc.

#### 2.2. List Collections

```bash
curl -L ${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/collections | jq .
```

_Expected output:_ A JSON object with a `collections` array listing available collections, such as the sample collection `TestCollection-LonLat16x16`.

#### 2.3. List Processes

```bash
curl -L ${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/processes | jq .
```

_Expected output:_ A JSON object with an array of processes. Use your terminal's scroll or `jq` to inspect the output.

---
## Usage

### openEO Web Editor

The deployment can be tested using the openEO Web Editor as a client - either the publicly hosted instance, or your own self-hosted deployment.

=== "Public Instance"

    ```bash
    xdg-open "https://editor.openeo.org?server=${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/"
    ```

    **Alternatively:**

    * Open the [openEO Web Editor](https://editor.openeo.org/)
    * Enter the `URL` of the server - `${HTTP_SCHEME}://openeo.${INGRESS_HOST}` (e.g. `https://openeo.myplatform.mydomain`)
    * Select `Connect`

=== "Self-Hosted (Optional)"

    Deploy your own instance from `scripts/processing/openeo-web-editor`:

    ```bash
    cd ../openeo-web-editor
    bash configure-openeo-web-editor.sh

    helm repo add eoepca https://eoepca.github.io/helm-charts/
    helm repo update eoepca
    helm upgrade -i openeo-web-editor eoepca/openeo-web-editor \
      --version 0.2.0 \
      --namespace openeo-web-editor \
      --create-namespace \
      --values generated-values.yaml
    ```

    Open it pre-connected to this deployment:

    ```bash
    source ~/.eoepca/state
    xdg-open "${HTTP_SCHEME}://${OPENEO_WEB_EDITOR_HOST}/?server=${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/"
    ```

**Login to service**

If OIDC authentication is enabled:

* Select `EOEPCA`
* Select `Log in with EOEPCA`  
  This redirects to authenticate via the IAM BB Keycloak instance
* Authenticate as a user - such as `eoepcauser`

**openEO Web Editor**

Successful login redirects to the `Welcome` page of the openEO Web Editor.

The web editor can be used to explore the capabilities of the openEO instance. For example, use the `Wizard` to download data from the default collection.

---

### openEO API Calls

The authentication method depends on whether you enabled OIDC during configuration.

#### Get an Access Token

=== "OIDC Authentication"

    This assumes use of the previously created `KEYCLOAK_TEST_USER` (default `eoepcauser`). See `IAM` section [Provision the Test User](./iam/main-iam.md#provision-the-test-user) for creation of the test users assumed by this guide.

    Request the access token:

    ```bash
    source ~/.eoepca/state
    ACCESS_TOKEN=$(
      curl --silent --show-error \
        -X POST \
        -d "username=${KEYCLOAK_TEST_USER}" \
        --data-urlencode "password=${KEYCLOAK_TEST_PASSWORD}" \
        -d "grant_type=password" \
        -d "client_id=${OPENEO_CLIENT_ID}" \
        -d "scope=openid profile email" \
        "${OIDC_ISSUER_URL%/}/protocol/openid-connect/token" |
        jq -r '.access_token'
    )
    echo "Access token: ${ACCESS_TOKEN}"

    AUTH_TOKEN="oidc/eoepca/${ACCESS_TOKEN}"
    ```

    If the Access Token is empty, ensure that the Keycloak client and user are correctly set up.

    We format the token as `oidc/eoepca/${ACCESS_TOKEN}` to comply with the `oidc_providers` variable in the Helm values.

=== "Basic Authentication"

    ```bash
    ACCESS_TOKEN=$(curl -s -u "testuser:testuser123" \
      "${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/credentials/basic" | jq -r '.access_token')
    AUTH_TOKEN="basic//${ACCESS_TOKEN}"
    ```

#### Submit a Job Using the "sum" Process

Submit a job that adds 5 and 6.5 by sending a process graph to the `/result` endpoint.

```bash
curl -X POST "${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/result" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${AUTH_TOKEN}" \
  -d '{
        "process": {
          "process_graph": {
            "sum": {
              "process_id": "sum",
              "arguments": {
                "data": [5,6.5]
              },
              "result": true
            }
          }
        }
      }'
```

**Expected output:**  
```json
11.5
```

This confirms that the "sum" process is operational and returning the correct computed sum.

#### Explore Available Processes

To see available processes, navigate to:

```bash
curl -L ${HTTP_SCHEME}://openeo.${INGRESS_HOST}/openeo/1.2/processes | jq .
```

You'll see a JSON object with an array of processes, each with example usage and descriptions. Follow the same process as above to submit jobs using any of these processes.

Your Access Token will eventually expire (if using OIDC). If you receive a 401 error, obtain a new token by running the `Get an Access Token` section again.

---

### openEO Python Client

Use the Python client to load a data cube and download the result as NetCDF.

#### Install Dependencies

Install Python and virtual environment support, for example on Ubuntu:

```bash
sudo apt update
sudo apt install -y python3 python3-venv
```

Create a virtual environment and install required packages:

```bash
python3 -m venv venv
source venv/bin/activate
pip install openeo xarray netCDF4 h5netcdf

source ~/.eoepca/state
export OPENEO_URL="${HTTP_SCHEME}://openeo.${INGRESS_HOST}"
```

#### Connect and Authenticate

Start a Python session and establish connection:

```bash
python
```

!!! tip
    You can also save the following Python snippets in `openeo-test.py` and run `python openeo-test.py`.

And then run:

```python
import openeo
import json
import os
import xarray

# Connect to openEO service
openeo_url = os.environ["OPENEO_URL"]
connection = openeo.connect(openeo_url)

connection.authenticate_oidc()

# If you disabled OIDC during configuration, authenticate with basic auth instead:
# connection.authenticate_basic("testuser", "testuser123")

# Define parameters for data access
collection_id = "TestCollection-LonLat16x16"
temporal_extent = "2024-09"
spatial_extent = {"west": 3, "south": 51, "east": 5, "north": 53}
```

#### Service Discovery

Quickly explore available collections and processes:

```python
print(f"Collections: {connection.list_collection_ids()}")
print(f"Process count: {len(connection.list_processes())}")
```

#### Execute Simple Processes

Test basic arithmetic operations:

```python
result = connection.execute({
    "add": {
        "process_id": "add",
        "arguments": {"x": 3, "y": 5},
        "result": True,
    }
})
print(f"3 + 5 = {result}")
```

#### Load and Download Data

Retrieve data from collections and save locally:

```python
cube_original = connection.load_collection(
    collection_id=collection_id,
    temporal_extent=temporal_extent,
    spatial_extent=spatial_extent,
    bands=["Longitude", "Latitude", "Day"],
)
cube_original.download("original.nc")

# Inspect downloaded data
ds = xarray.load_dataset("original.nc")
print(ds)
```

For multi-step processing chains, band mathematics, and other process-graph building blocks, see the [Jupyter Notebook](#notebook) in the [Demonstration](#demonstration) section.

#### Clean Up

Exit Python and deactivate the virtual environment:

```python
exit()
```

```bash
deactivate
```

---

## Demonstration

### Notebook

We have a suite of example Jupyter notebooks than can be run locally...

```bash
../../../notebooks/run.sh 8888 openeo-geotrellis
```

The <a href="http://localhost:8888/lab/tree/openeo-geotrellis/openeo-geotrellis.ipynb" target="_blank">openEO GeoTrellis notebook</a> demonstrates usage of the openEO GeoTrellis BB.

### Tutorial

We have a suite of web-based interactive tutorials that can be run locally using `localcoda` as described in the <a href="https://github.com/EOEPCA/eoepca-killercoda/tree/eoepca-2.1#running-on-localcoda" target="_blank">README (Running on localcoda)</a>.

The <a href="https://github.com/EOEPCA/eoepca-killercoda/tree/eoepca-2.1/processing/openeo-geotrellis" target="_blank">openEO GeoTrellis tutorial</a> demonstrates deployment and usage of the openEO GeoTrellis BB.

---

## Uninstallation

To uninstall the OpenEO Geotrellis deployment:

```bash
kubectl delete -f openeo-geotrellis/generated-ingress.yaml --ignore-not-found
kubectl delete -f openeo-geotrellis/generated-iam.yaml --ignore-not-found

helm uninstall openeo-geotrellis-openeo -n openeo-geotrellis || true
helm uninstall openeo-geotrellis-zookeeper -n openeo-geotrellis || true
helm uninstall openeo-geotrellis-sparkoperator -n openeo-geotrellis || true

kubectl delete -f openeo-geotrellis/batch-jobs-rbac.yaml --ignore-not-found

kubectl delete namespace openeo-geotrellis
```

---

## Further Reading & Official Docs

- [openEO Documentation](https://open-eo.github.io/openeo-api/)
- [openEO Geotrellis GitHub Repository](https://github.com/Open-EO/openeo-geotrellis-kubernetes)
