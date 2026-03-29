# Scenario 1 — Pods Running But Application is Unreachable

## Situation
Pods show `Running` in `kubectl get pods` but the external URL times out. No recent code changes.

---

## 1. First 3 kubectl commands

```bash
# 1. Check the Service — is it selecting the right pods and does it have an endpoint?
kubectl get svc -n <namespace>
kubectl describe svc <service-name> -n <namespace>

# 2. Check Endpoints — if this is empty, the Service is not reaching any pod
kubectl get endpoints <service-name> -n <namespace>

# 3. Check Ingress — is the address assigned? Any error events?
kubectl describe ingress <ingress-name> -n <namespace>
```

If endpoints are empty, the problem is between the Service and the pods (label mismatch).
If endpoints are populated but the URL still times out, the problem is above the Service — Ingress or network/cloud layer.

---

## 2. Which resource to check first and why

Work from the outside in:

- **Ingress first** — the external URL goes through the Ingress. If the Ingress has no address assigned or shows errors, nothing external will work regardless of what the pods are doing.
- **Service second** — check that `selector` labels match the pod labels exactly. A single typo here means endpoints stay empty and the Service routes to nothing.
- **Deployment third** — pods are already Running so the Deployment is likely fine, but check `readinessProbe` — a pod can be Running but not Ready, which means the Service will not send it traffic.
- **NSG / Security Group last** — if all Kubernetes resources look correct, the block is at the network layer outside Kubernetes.

---

## 3. Testing at each layer

**Pod level** — exec into a pod and curl localhost directly:
```bash
kubectl exec -it <pod-name> -n <namespace> -- curl http://localhost:<container-port>
```
If this fails, the app itself is broken (not a networking issue).

**Service level** — port-forward the Service and hit it locally:
```bash
kubectl port-forward svc/<service-name> 8080:<service-port> -n <namespace>
curl http://localhost:8080
```
If this works but the external URL does not, the problem is at Ingress or above.

**Ingress level** — port-forward the Ingress controller pod directly:
```bash
kubectl port-forward -n ingress-nginx pod/<ingress-controller-pod> 8080:80
curl -H "Host: your-app.example.com" http://localhost:8080
```
If this works, the Ingress config is fine and the problem is the cloud load balancer or DNS.

**DNS** — verify the external URL resolves to the right IP:
```bash
nslookup your-app.example.com
dig your-app.example.com
```

---

## 4. Azure-specific causes (AKS)

Even when all Kubernetes resources look correct:

1. **NSG blocking traffic to the load balancer** — AKS creates an Azure Load Balancer for `LoadBalancer` type Services. If the NSG on the node subnet or the AKS-managed NSG does not allow inbound traffic on the service port, connections time out at the network layer before reaching Kubernetes. Check NSG rules in the MC_ resource group.

2. **Azure Load Balancer health probe failing** — the ALB sends health probes to the node on the NodePort. If the probe is failing (wrong port, pod not ready, NSG blocking the probe port), the ALB marks all backends as unhealthy and drops all traffic — even though the pods show Running inside the cluster. Check the Load Balancer → Backend pools → Health status in the Azure portal.

---

## 4b. AWS-specific causes (EKS)

1. **Security Group on the worker nodes not allowing traffic from the Load Balancer** — the ALB or NLB sends traffic to the node's NodePort. If the node security group does not allow inbound on the NodePort range (30000-32767) from the load balancer security group, traffic is silently dropped. This is the most common EKS networking issue.

2. **Target Group health checks failing** — the AWS Load Balancer Controller registers pod IPs or node ports as targets. If the target group health check is misconfigured (wrong port, wrong path, or the readiness probe is failing), all targets show unhealthy and the load balancer returns 502/504 or times out. Check EC2 → Target Groups → Targets tab for health status and the failure reason.

---

