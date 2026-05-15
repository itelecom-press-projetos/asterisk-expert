###############################################################################
# Variáveis — projeto-06-geo-routing
###############################################################################

variable "regions" {
  description = "Regiões AWS que receberão um Asterisk cada"
  type        = list(string)
  default     = ["us-east-1", "sa-east-1", "eu-west-1"]
  # Nota: os providers no main.tf são fixos para essas 3 regiões.
  # Alterar a lista exige adicionar/remover blocos provider correspondentes.
}

variable "instance_type" {
  description = "Tipo da EC2 para cada nó Asterisk"
  type        = string
  default     = "t3.medium"
}

variable "key_name" {
  description = "Nome do key pair EC2 (precisa existir nas 3 regiões)"
  type        = string
  # Exemplo: "geo-routing-key" — crie com:
  #   aws ec2 import-key-pair --region <r> --key-name geo-routing-key \
  #     --public-key-material fileb://~/.ssh/id_ed25519.pub
}

variable "opensips_version" {
  description = "Versão do OpenSIPS a instalar via Ansible"
  type        = string
  default     = "3.5"
}

variable "asterisk_version" {
  description = "Versão major do Asterisk"
  type        = string
  default     = "22"
}

variable "spot_max_price_usd_hour" {
  description = "Preço máximo (USD/hora) para spot instance"
  type        = string
  default     = "0.05"
}
