output "api_endpoint" {
  description = "URL HTTPS pública do API Gateway (use este endereço no cliente/Postman/Frontend)"
  value       = aws_apigatewayv2_api.main.api_endpoint
}

output "api_id" {
  description = "ID do HTTP API Gateway"
  value       = aws_apigatewayv2_api.main.id
}

output "authorizer_id" {
  description = "ID do Lambda Authorizer"
  value       = aws_apigatewayv2_authorizer.jwt.id
}
