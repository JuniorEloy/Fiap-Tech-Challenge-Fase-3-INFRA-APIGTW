variable "aws_region" {
  description = "Região AWS"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefixo dos recursos do projeto"
  type        = string
  default     = "mecanicar"
}

variable "eks_backend_url" {
  description = "URL base do serviço no EKS (ex.: http://<EC2_PUBLIC_IP>:30080 para NodePort gratuito ou http://<ELB_DNS> para LoadBalancer)"
  type        = string
  default     = "http://eks-backend.example.com:30080"

  validation {
    condition     = can(regex("^https?://[^/]+$", var.eks_backend_url))
    error_message = "eks_backend_url deve começar com http:// ou https:// e não deve terminar com barra (/)."
  }
}

variable "cors_allowed_origins" {
  description = "Origens permitidas no CORS (não use '*' quando allow_credentials = true)"
  type        = list(string)
  default     = ["http://localhost:3000", "http://localhost:5173"]
}

variable "authorizer_cache_ttl_seconds" {
  description = "TTL do cache da Lambda Authorizer em segundos (0 desativa cache; 60-300 reduz invocações e custos)"
  type        = number
  default     = 60
}

variable "default_throttling_rate_limit" {
  description = "Limite padrão de requisições por segundo no stage"
  type        = number
  default     = 25
}

variable "default_throttling_burst_limit" {
  description = "Limite padrão de rajada (burst) no stage"
  type        = number
  default     = 50
}
