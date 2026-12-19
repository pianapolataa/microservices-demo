#!/usr/bin/env bash
# Show the deployed system working. Exits non-zero if any check fails.
set -euo pipefail

CLUSTER=${CLUSTER:-kind}
NS=consistent-updates
PORT=${PORT:-8090}
URL="http://localhost:$PORT"
VERSIONED="shippingservice productcatalogservice"
k() { kubectl --context "kind-$CLUSTER" -n "$NS" "$@"; }
step() { printf '\n== %s\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# call <address> <service/method> [json]
call() {
  local json=${3:-}
  k exec grpc-client -- grpcurl -plaintext -max-time 5 -import-path /protos -proto demo.proto \
    -d "${json:-"{}"}" "$1" "hipstershop.$2"
}
ready_count() { # number of ready workers behind a Service
  local ready
  ready=$(k get endpointslices -l "kubernetes.io/service-name=$1" \
    -o go-template='{{range .items}}{{range .endpoints}}{{if .conditions.ready}}x{{end}}{{end}}{{end}}')
  echo "${#ready}"
}

step "1. Workers: one Deployment per service"
k get deploy
echo
k get pods -l 'app in (shippingservice,productcatalogservice)' -L version

step "2. Two Services per Deployment"
for svc in $VERSIONED; do
  old=$(ready_count "$svc-old"); new=$(ready_count "$svc-new")
  echo "$svc-old: $old workers    $svc-new: $new workers"
  [ "$old" -gt 0 ] || fail "$svc-old has no workers"
  [ "$new" -eq 0 ] || fail "$svc-new should be empty (run deploy.sh to reset)"
done

step "3. Direct gRPC calls to the old versions"
QUOTE='{"items":[{"product_id":"OLJCESPC7Z","quantity":6}]}'
call productcatalogservice-old:3550 ProductCatalogService/GetProduct '{"id":"OLJCESPC7Z"}' | grep -E '"(id|name)"'
start=$(date -u +%Y-%m-%dT%H:%M:%SZ)
call shippingservice-old:50051 ShippingService/GetQuote "$QUOTE"
for _ in $(seq 19); do call shippingservice-old:50051 ShippingService/GetQuote "$QUOTE" >/dev/null; done
echo "20 GetQuote calls, by the worker that served them:"
for pod in $(k get pods -l app=shippingservice -o name); do
  echo "  $pod  $(k logs "$pod" --since-time="$start" | grep -c 'GetQuote. received' || true)"
done

step "4. The new versions have no workers, so calls fail"
expect_unreachable() {
  local out
  if out=$(call "$@" 2>&1); then fail "$1 answered, but it should have no workers"; fi
  echo "$out" | grep -q 'Failed to dial' || fail "$1 failed for another reason: $out"
  echo "$1: unreachable, as expected"
}
expect_unreachable shippingservice-new:50051 ShippingService/GetQuote "$QUOTE"
expect_unreachable productcatalogservice-new:3550 ProductCatalogService/ListProducts

step "5. A customer order through the website"
tmp=$(mktemp -d)
# Not through k(): the trap must stop kubectl itself, not a wrapper subshell.
kubectl --context "kind-$CLUSTER" -n "$NS" port-forward svc/frontend "$PORT:80" >"$tmp/pf.log" 2>&1 &
pf=$!
trap 'kill $pf 2>/dev/null || true; wait $pf 2>/dev/null || true; rm -rf "$tmp"' EXIT
for _ in $(seq 30); do
  kill -0 $pf 2>/dev/null || fail "port-forward: $(cat "$tmp/pf.log")"
  curl -fs "$URL/_healthz" >/dev/null 2>&1 && break
  sleep 0.5
done
web() { curl -fsS -b "$tmp/jar" -c "$tmp/jar" "$@"; }
web "$URL/" >/dev/null;                   echo "home page      ok"
web "$URL/product/OLJCESPC7Z" >/dev/null; echo "product page   ok"
web -o /dev/null -d 'product_id=OLJCESPC7Z&quantity=6' "$URL/cart"; echo "add 6 to cart  ok"
web "$URL/cart" >/dev/null;               echo "cart page      ok"
web "$URL/cart/checkout" \
  -d 'email=someone@example.com' -d 'street_address=1600 Amphitheatre Parkway' -d 'zip_code=94043' \
  -d 'city=Mountain View' -d 'state=CA' -d 'country=United States' \
  -d 'credit_card_number=4432801561520454' -d 'credit_card_expiration_month=1' \
  -d "credit_card_expiration_year=$(( $(date +%Y) + 1 ))" -d 'credit_card_cvv=672' >"$tmp/order.html"
tracking=$(grep -oE '[A-Z]{2}-[0-9]+-[0-9]+' "$tmp/order.html" | head -1) || fail "no tracking ID on the order page"
echo "checkout       ok, tracking ID $tracking"

printf '\nAll checks passed.\n'
