# Consistent updates on Online Boutique

Online Boutique on a local kind cluster, with `shippingservice` and `productcatalogservice` set up for versioned updates. Nothing under `src/` or `kustomize/` is changed.

```
frontend, checkout ------------------> shippingservice-old -------> 3 pods (version=old)
                                       shippingservice-new -------> (empty)
frontend, checkout, recommendation --> productcatalogservice-old -> 3 pods (version=old)
                                       productcatalogservice-new -> (empty)
```

Every service runs 3 workers (pods), except `redis-cart`, cart's data store, which runs 1. Shipping and product catalog each have **one Deployment** and **two Services** that select pods by their `version` label. Changing the label in the Deployment's pod template replaces old pods with new ones, and they move from the `-old` Service to the `-new` one.

## Setup

You need:
- **Docker**, running, with at least 6 GiB of memory (Docker Desktop > Settings > Resources)
- **kind** and **kubectl** (on macOS: `brew install kind kubectl`)

Then, from the repo root:

```sh
./consistent-updates/deploy.sh   # creates a kind cluster named "kind" if needed, builds, deploys
./consistent-updates/demo.sh     # checks the setup, calls the services, places an order
```

The first deploy takes a few minutes while it builds images and pulls the others. To use a different cluster, set `CLUSTER`, e.g. `CLUSTER=my-cluster ./consistent-updates/deploy.sh`. If port 8090 is taken, run the demo with `PORT=8095`.

## Use it

Open the shop:

```sh
kubectl --context kind-kind -n consistent-updates port-forward svc/frontend 8090:80
```

Then go to http://localhost:8090.

Watch which workers serve requests:

```sh
kubectl --context kind-kind -n consistent-updates logs -f -l app=shippingservice --prefix | grep received
```

Call a service directly:

```sh
kubectl --context kind-kind -n consistent-updates exec grpc-client -- grpcurl -plaintext \
  -import-path /protos -proto demo.proto \
  -d '{"items":[{"product_id":"OLJCESPC7Z","quantity":6}]}' \
  shippingservice-old:50051 hipstershop.ShippingService/GetQuote
```

Remove it:

```sh
kubectl --context kind-kind delete namespace consistent-updates   # just this app
kind delete cluster --name kind                                   # or the whole cluster
```

## Files

| File | Purpose |
|---|---|
| `k8s/kustomization.yaml` | Builds on `kustomize/base`: namespace, 3 workers per service, `version` labels, `-old`/`-new` Services, callers pointed at `-old`, no load generator |
| `k8s/shippingservice.yaml`, `k8s/productcatalogservice.yaml` | The `-old`/`-new` Service pairs |
| `k8s/grpc-client.yaml`, `grpc-client/Dockerfile` | A pod with `grpcurl` and the protos, for direct calls |
| `deploy.sh` | Preflight checks, cluster, image builds, deploy |
| `demo.sh` | End-to-end checks; exits non-zero if any fail |

## Known limits

- **Callers stick to one worker.** gRPC keeps one long-lived connection, and a Service only picks a pod when a connection opens. All of a caller's requests therefore reach the same worker. Per-request routing needs the proxy.
- **Callers are fixed to `-old`.** Nothing switches them to `-new`, so finishing a rollout leaves `-old` empty and breaks the shop until something routes to `-new`.
