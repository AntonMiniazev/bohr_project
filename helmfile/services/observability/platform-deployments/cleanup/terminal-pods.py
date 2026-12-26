"""Remove old terminal ReplicaSet pods after their replacements are ready."""

import json
import os
import ssl
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

SERVICE_ACCOUNT = Path("/var/run/secrets/kubernetes.io/serviceaccount")
TLS = ssl.create_default_context(cafile=str(SERVICE_ACCOUNT / "ca.crt"))
API = "https://kubernetes.default.svc"
CUTOFF = datetime.now(timezone.utc) - timedelta(minutes=10)


def request(path, body=None):
    headers = {"Authorization": f"Bearer {(SERVICE_ACCOUNT / 'token').read_text().strip()}"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    req = Request(API + path, data=body, headers=headers, method="DELETE" if body else "GET")
    with urlopen(req, context=TLS, timeout=15) as response:
        return json.load(response)


def old_terminal_pod(pod):
    status = pod["status"]
    phase = status.get("phase")
    if phase not in {"Succeeded", "Failed"}:
        return False
    if phase == "Failed" and status.get("message") != (
        "Pod was terminated in response to imminent node shutdown."
    ):
        return False

    times = []
    for key in ("containerStatuses", "initContainerStatuses"):
        for container in status.get(key, []):
            finished = container.get("state", {}).get("terminated", {}).get("finishedAt")
            if finished:
                times.append(finished)
    for condition in status.get("conditions", []):
        if (
            condition.get("type") == "DisruptionTarget"
            and condition.get("status") == "True"
            and condition.get("reason") == "TerminationByKubelet"
            and condition.get("lastTransitionTime")
        ):
            times.append(condition["lastTransitionTime"])
    return bool(times) and max(datetime.fromisoformat(time) for time in times) <= CUTOFF


def clean(namespace):
    pods = f"/api/v1/namespaces/{namespace}/pods"
    replicasets = f"/apis/apps/v1/namespaces/{namespace}/replicasets"
    for pod in request(pods)["items"]:
        meta = pod["metadata"]
        if meta.get("deletionTimestamp") or not old_terminal_pod(pod):
            continue
        owner = next(
            (ref for ref in meta.get("ownerReferences", []) if ref.get("controller")), {}
        )
        if owner.get("kind") != "ReplicaSet":
            continue
        try:
            replica_set = request(f"{replicasets}/{owner['name']}")
            desired = replica_set["spec"].get("replicas", 0)
            if (
                replica_set["metadata"]["uid"] != owner["uid"]
                or replica_set["metadata"].get("deletionTimestamp")
                or desired < 1
                or replica_set["status"].get("readyReplicas", 0) < desired
                or replica_set["status"].get("observedGeneration", 0)
                != replica_set["metadata"]["generation"]
            ):
                continue
            request(
                f"{pods}/{meta['name']}",
                json.dumps({
                    "preconditions": {
                        "uid": meta["uid"],
                        "resourceVersion": meta["resourceVersion"],
                    }
                }).encode(),
            )
        except HTTPError as exc:
            if exc.code in (404, 409):
                continue
            raise
        print(f"Removed {pod['status']['phase']} pod {namespace}/{meta['name']}", flush=True)


for name in os.environ["CLEANUP_NAMESPACES"].split():
    clean(name)
