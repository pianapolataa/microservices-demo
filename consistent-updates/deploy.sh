#!/usr/bin/env bash
# Build the versioned services, load them into a local kind cluster, and deploy.
# Needs only Docker (running), kind and kubectl. Creates the cluster if it is missing.
# Safe to re-run; it also resets shipping and product catalog to the old version
# (first run "kubectl rollout resume" on any Deployment you paused).
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER=${CLUSTER:-kind}
NS=consistent-updates
k() { kubectl --context "kind-$CLUSTER" -n "$NS" "$@"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# --- Preflight
for tool in docker kind kubectl; do
  command -v "$tool" >/dev/null || die "$tool is not installed (on macOS: brew install $tool)"
done
docker info >/dev/null 2>&1 || die "Docker is not running. Start Docker and try again."
mem_gib=$(( $(docker info --format '{{.MemTotal}}') / 1024 / 1024 / 1024 ))
if [ "$mem_gib" -lt 6 ]; then
  echo "WARNING: Docker has ${mem_gib} GiB of memory; about 6 GiB is needed for 3 workers per service."
  echo "         Raise it in Docker Desktop > Settings > Resources, or pods may fail to start."
fi

# --- Cluster
if ! kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  echo "Creating kind cluster '$CLUSTER'..."
  kind create cluster --name "$CLUSTER" --wait 2m
fi
kubectl --context "kind-$CLUSTER" get nodes >/dev/null 2>&1 ||
  die "kind cluster '$CLUSTER' is not reachable. If it was stopped, start its container: docker start $CLUSTER-control-plane"

# --- Images: build the versioned services for this machine's architecture.
# No provenance, so an unchanged build keeps the same image ID (see the patch below).
ARCH=$(docker version --format '{{.Server.Arch}}')
images=()
for svc in shippingservice productcatalogservice; do
  echo "Building $svc..."
  docker build -q --provenance=false --platform "linux/$ARCH" --build-arg BUILDPLATFORM="linux/$ARCH" \
    --build-arg TARGETARCH="$ARCH" -t "$NS/$svc:old" "src/$svc"
  images+=("$NS/$svc:old")
done
docker build -q --provenance=false -t "$NS/grpc-client:dev" -f consistent-updates/grpc-client/Dockerfile protos
images+=("$NS/grpc-client:dev")
for image in "${images[@]}"; do kind load docker-image --name "$CLUSTER" "$image"; done

# --- Deploy and wait (the first run also pulls the other services' images)
k apply -k consistent-updates/k8s
# The tag stays ":old" across rebuilds, so stamp the image ID on the pod template:
# rebuilt code restarts the workers, and an unchanged image changes nothing.
for svc in shippingservice productcatalogservice; do
  id=$(docker image inspect --format '{{.Id}}' "$NS/$svc:old")
  k patch deploy "$svc" -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"consistent-updates/image-id\":\"$id\"}}}}}"
done
for d in $(k get deploy -o name); do k rollout status "$d" --timeout=10m; done
k wait --for=condition=Ready pod/grpc-client --timeout=2m

echo
echo "Deployed. Next: ./consistent-updates/demo.sh"
