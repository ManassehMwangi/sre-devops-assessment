# Test 2 — Infrastructure Automation

## Part A — Tool Choice & Justification

### Which tools did I use?

**Terraform + Ansible.**

### Why this combination?

Terraform and Ansible solve different problems and combining them is the standard real-world pattern:

| Concern | Tool | Why |
|---|---|---|
| Provision cloud resources (VPC, EC2, SGs, EIP) | Terraform | Declarative, idempotent, tracks state, native AWS provider |
| Configure what runs on the instance (nginx, users, hostname) | Ansible | Agentless SSH-based config, readable YAML, idempotent modules |

Terraform is the right tool for infrastructure because it models the desired state of cloud resources and handles dependencies automatically (e.g. subnet must exist before EC2, IGW before EIP). It also gives you a plan before applying, which is critical for production safety.

Ansible takes over once the instance exists. It is agentless — it just needs SSH — so there is nothing to install on the target. It is also idempotent: running the playbook twice produces the same result without side effects.

I could have done everything in Terraform using `remote-exec` provisioners, but that is fragile (no retry logic, no idempotency, hard to test). Ansible is the right tool for configuration.

### How are secrets handled?

- `allowed_ssh_cidr` (your public IP) is declared `sensitive = true` in `variables.tf` so Terraform redacts it from plan output.
- All variable values live in `terraform.tfvars` which is **gitignored** — only `terraform.tfvars.example` is committed.
- The SSH private key (`intel.pem`) never touches Terraform or Ansible config files — it stays on the operator's machine and is referenced by path only.
- AWS credentials are read from the environment (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`) or from `~/.aws/credentials` — never hardcoded.
- In production I would use an S3 + DynamoDB remote backend for Terraform state, and IAM roles with least-privilege policies instead of long-lived access keys.

---

## Part B — What is Provisioned

```
AWS Region: us-east-1
│
└── VPC: vpc-sre-assessment (10.0.0.0/16)  [vpc-090ca0cebb6adcbba]
    │
    ├── subnet-public  (10.0.1.0/24)  ← Instance 1 lives here
    │   Route table → Internet Gateway (0.0.0.0/0)
    │   Security Group: sre-instance1-gateway
    │       Inbound:  SSH port 22    from operator IP only
    │                 HTTP port 80   from 0.0.0.0/0
    │                 HTTPS port 443 from 0.0.0.0/0
    │       Outbound: all allowed
    │
    └── subnet-private (10.0.2.0/24)  ← Instance 2 lives here
        Route table → no internet route
        Security Group: sre-instance2-appserver
            Inbound:  all traffic from 10.0.1.0/24 (instance 1 only)
            Outbound: all allowed

Instance 1 — instance1-gateway   (Ubuntu 22.04, t3.micro)
  Public IP:  100.50.239.251 (Elastic IP, static)
  Private IP: 10.0.1.190
  Purpose:    Gateway / reverse proxy / bastion

Instance 2 — instance2-appserver (Ubuntu 22.04, t3.micro)
  Public IP:  none
  Private IP: 10.0.2.27
  Purpose:    Internal app server, only reachable from instance 1
```

### Ansible — what it configures on instance 1

All four tasks from the assessment were completed:

1. Sets the system hostname to `sre-gateway`
2. Installs and starts nginx (enabled on boot)
3. Deploys a custom `index.html` — verified with `curl http://100.50.239.251`
4. Creates a `deploy` user with passwordless sudo and SSH key access

Why these tasks: hostname + nginx + a non-root deploy user are the three most common first steps after provisioning a gateway VM in a real environment. Together they make the instance identifiable, serving traffic, and ready for automated deployments without using the root/ubuntu account.

Note on Ansible execution: Ansible does not run natively on Windows. The playbook was run in local mode directly on instance 1 (a legitimate pattern for bootstrapping). In a team environment this would run from a Linux control node or CI/CD pipeline.

---

## Steps to Run

### Prerequisites

- [Terraform >= 1.5](https://developer.hashicorp.com/terraform/install)
- [Ansible >= 2.14](https://docs.ansible.com/ansible/latest/installation_guide/index.html)
- AWS CLI configured (`aws configure` or environment variables)
- An existing EC2 key pair in your AWS account (EC2 → Key Pairs)
- The matching private key at `~/.ssh/id_rsa`

### 1. Configure AWS credentials

```bash
aws configure
# or export AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY
aws sts get-caller-identity   # verify
```

### 2. Configure Terraform variables

```bash
cd test-2-automation/terraform
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars`:

```hcl
key_pair_name    = "your-key-pair-name"   # must exist in AWS already
allowed_ssh_cidr = "203.0.113.42/32"      # curl ifconfig.me, then append /32
```

### 3. Provision infrastructure

```bash
terraform init
terraform plan -out=tfplan
# Review the plan, then:
terraform apply tfplan
```

Note the outputs — you need `instance1_public_ip` for Ansible.

### 4. Configure instance 1 with Ansible

Ansible requires a Linux control node. On Windows, run the playbook directly on instance 1 in local mode:

```bash
# Copy playbook to instance 1
scp -i ~/Desktop/keys/intel.pem ansible/playbook.yml ubuntu@<INSTANCE1_PUBLIC_IP>:~/playbook.yml

# SSH in
ssh -i ~/Desktop/keys/intel.pem ubuntu@<INSTANCE1_PUBLIC_IP>

# On the instance — install Ansible and create local inventory
sudo apt update && sudo apt install -y ansible
echo "[gateway]
localhost ansible_connection=local" > ~/inventory.ini

# Run the playbook
ansible-playbook -i ~/inventory.ini playbook.yml --become \
  -e "deploy_ssh_pubkey=$(cat ~/.ssh/authorized_keys | head -1)"
```

On Linux/Mac you can run it as a proper control node:
```bash
cd ansible
sed -i 's/<INSTANCE1_PUBLIC_IP>/YOUR_IP_HERE/' inventory.ini
ansible-playbook -i inventory.ini playbook.yml \
  -e "deploy_ssh_pubkey=$(cat ~/Desktop/keys/intel.pub)"
```

### 5. Verify

```bash
# nginx should respond:
curl http://$(cd ../terraform && terraform output -raw instance1_public_ip)

# SSH to instance 1:
ssh ubuntu@<INSTANCE1_PUBLIC_IP>

# From instance 1, SSH to instance 2 (private only):
ssh ubuntu@<INSTANCE2_PRIVATE_IP>
```

### Teardown

```bash
cd test-2-automation/terraform
terraform destroy
```

---

## What I Would Add in Production

- **Remote state**: Terraform state in S3 with DynamoDB locking and server-side encryption
- **IAM roles**: EC2 instance profiles instead of key-based access; least-privilege policies
- **NAT Gateway**: Give instance 2 outbound internet access (for package installs) without a public IP
- **Bastion / SSM**: Replace the public SSH rule with AWS Systems Manager Session Manager — no port 22 exposed at all
- **Ansible Vault**: Encrypt any secrets in playbooks with `ansible-vault`
- **CI/CD**: `terraform plan` on PR, `terraform apply` on merge via GitHub Actions with OIDC (no stored AWS keys)
- **Monitoring**: CloudWatch agent on both instances, alarms on CPU/disk/memory, VPC Flow Logs for network visibility
- **Tagging strategy**: Consistent tags (`Environment`, `Owner`, `CostCentre`) on all resources
