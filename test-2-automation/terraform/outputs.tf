output "instance1_public_ip" {
  description = "Elastic IP of instance 1 (gateway) — use this for SSH and HTTP"
  value       = aws_eip.instance1.public_ip
}

output "instance1_private_ip" {
  description = "Private IP of instance 1 within the VPC"
  value       = aws_instance.instance1.private_ip
}

output "instance2_private_ip" {
  description = "Private IP of instance 2 (app server) — only reachable from instance 1"
  value       = aws_instance.instance2.private_ip
}

output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.main.id
}

output "ssh_command" {
  description = "SSH command to connect to instance 1"
  value       = "ssh ${var.admin_username}@${aws_eip.instance1.public_ip}"
}
