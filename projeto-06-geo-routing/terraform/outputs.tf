###############################################################################
# Outputs — IPs públicos das 3 regiões + LB OpenSIPS + buckets S3
###############################################################################

output "asterisk_us_east_1_ip" {
  description = "IP público do Asterisk em us-east-1"
  value       = aws_instance.asterisk_us.public_ip
}

output "asterisk_sa_east_1_ip" {
  description = "IP público do Asterisk em sa-east-1"
  value       = aws_instance.asterisk_sa.public_ip
}

output "asterisk_eu_west_1_ip" {
  description = "IP público do Asterisk em eu-west-1"
  value       = aws_instance.asterisk_eu.public_ip
}

output "opensips_lb_ip" {
  description = "IP público do OpenSIPS edge (dispatcher)"
  value       = aws_instance.opensips_lb.public_ip
}

output "opensips_lb_dns" {
  description = "DNS público do OpenSIPS edge"
  value       = aws_instance.opensips_lb.public_dns
}

output "s3_recordings_us" {
  description = "Bucket de gravações us-east-1"
  value       = aws_s3_bucket.rec_us.bucket
}

output "s3_recordings_sa" {
  description = "Bucket de gravações sa-east-1"
  value       = aws_s3_bucket.rec_sa.bucket
}

output "s3_recordings_eu" {
  description = "Bucket de gravações eu-west-1"
  value       = aws_s3_bucket.rec_eu.bucket
}

output "s3_recordings_global" {
  description = "Bucket global de auditoria (replicação async dos 3 regionais)"
  value       = aws_s3_bucket.rec_global.bucket
}

# Bloco pronto para colar no ansible/inventory
output "ansible_inventory_snippet" {
  description = "Cole isto em ansible/inventory.example trocando os IPs"
  value = <<-EOT
    [us_east_1]
    ${aws_instance.asterisk_us.public_ip} ansible_user=admin region=us-east-1

    [sa_east_1]
    ${aws_instance.asterisk_sa.public_ip} ansible_user=admin region=sa-east-1

    [eu_west_1]
    ${aws_instance.asterisk_eu.public_ip} ansible_user=admin region=eu-west-1

    [opensips]
    ${aws_instance.opensips_lb.public_ip} ansible_user=admin role=edge

    [asterisk:children]
    us_east_1
    sa_east_1
    eu_west_1
  EOT
}
