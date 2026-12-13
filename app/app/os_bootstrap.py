"""Prepare the OpenSearch domain for log shipping. Runs in-cluster as a Helm hook Job.

Creates a write role for Fluent Bit, maps the Fluent Bit IAM role to it, and adds an
index-state-management policy that deletes log indices after a few days.
Safe to run repeatedly: every call is a PUT of the full desired document.
"""
import os
import sys
import time

import requests

ENDPOINT = "https://" + os.environ["OS_ENDPOINT"].removeprefix("https://")
AUTH = (os.environ["OS_USER"], os.environ["OS_PASSWORD"])
FLUENTBIT_ROLE_ARN = os.environ["FLUENTBIT_ROLE_ARN"]
RETENTION_DAYS = int(os.getenv("LOG_RETENTION_DAYS", "3"))
INDEX_PATTERN = "logs-*"


def call(method: str, path: str, body: dict | None = None, ok=(200, 201)) -> requests.Response:
    response = requests.request(method, ENDPOINT + path, json=body, auth=AUTH, timeout=30)
    if response.status_code not in ok:
        raise RuntimeError(f"{method} {path} -> {response.status_code}: {response.text[:300]}")
    return response


def wait_for_domain(attempts: int = 30) -> None:
    for attempt in range(1, attempts + 1):
        try:
            call("GET", "/_cluster/health")
            return
        except Exception as error:  # the domain can take a moment after Terraform returns
            print(f"domain not ready ({attempt}/{attempts}): {error}", flush=True)
            time.sleep(10)
    sys.exit("OpenSearch domain did not become reachable")


def main() -> None:
    wait_for_domain()

    call("PUT", "/_plugins/_security/api/roles/log_writer", {
        "cluster_permissions": ["cluster_monitor", "cluster_composite_ops"],
        "index_permissions": [{
            "index_patterns": [INDEX_PATTERN],
            "allowed_actions": ["indices_all"],
        }],
    })
    call("PUT", "/_plugins/_security/api/rolesmapping/log_writer", {
        "backend_roles": [FLUENTBIT_ROLE_ARN],
    })
    print(f"mapped {FLUENTBIT_ROLE_ARN} to role log_writer")

    policy = {
        "policy": {
            "description": f"Delete log indices after {RETENTION_DAYS} days",
            "default_state": "hot",
            "states": [
                {
                    "name": "hot",
                    "actions": [],
                    "transitions": [{
                        "state_name": "delete",
                        "conditions": {"min_index_age": f"{RETENTION_DAYS}d"},
                    }],
                },
                {"name": "delete", "actions": [{"delete": {}}], "transitions": []},
            ],
            "ism_template": [{"index_patterns": [INDEX_PATTERN], "priority": 100}],
        }
    }
    path = "/_plugins/_ism/policies/logs-retention"
    existing = requests.get(ENDPOINT + path, auth=AUTH, timeout=30)
    if existing.status_code == 200:
        # Updating an ISM policy requires the current sequence number and primary term.
        meta = existing.json()
        path += f"?if_seq_no={meta['_seq_no']}&if_primary_term={meta['_primary_term']}"
    call("PUT", path, policy)
    print(f"retention policy set to {RETENTION_DAYS} days for {INDEX_PATTERN}")


if __name__ == "__main__":
    main()
