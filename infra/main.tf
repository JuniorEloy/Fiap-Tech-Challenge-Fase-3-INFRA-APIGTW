# ------------------------------------------------------------------------------
# 1. Descoberta das Lambdas via SSM Parameter Store
# ------------------------------------------------------------------------------
data "aws_ssm_parameter" "lambda_login_arn" {
  name = "/${var.project_name}/lambda/login_arn"
}

data "aws_ssm_parameter" "lambda_refresh_arn" {
  name = "/${var.project_name}/lambda/refresh_arn"
}

data "aws_ssm_parameter" "lambda_authorizer_arn" {
  name = "/${var.project_name}/lambda/authorizer_arn"
}

data "aws_lambda_function" "login" {
  function_name = data.aws_ssm_parameter.lambda_login_arn.value
}

data "aws_lambda_function" "refresh" {
  function_name = data.aws_ssm_parameter.lambda_refresh_arn.value
}

data "aws_lambda_function" "authorizer" {
  function_name = data.aws_ssm_parameter.lambda_authorizer_arn.value
}

data "aws_ssm_parameter" "eks_backend_url" {
  count = var.eks_backend_url == "" ? 1 : 0
  name  = "/${var.project_name}/eks/backend_url"
}

locals {
  eks_backend_url = trimsuffix(
    var.eks_backend_url != "" ? var.eks_backend_url : data.aws_ssm_parameter.eks_backend_url[0].value,
    "/"
  )
}

# ------------------------------------------------------------------------------
# 2. API Gateway HTTP API (v2) — ~70% mais barato que REST API e com TLS nativo
# ------------------------------------------------------------------------------
resource "aws_apigatewayv2_api" "main" {
  name          = "${var.project_name}-http-api"
  protocol_type = "HTTP"
  description   = "Porta de entrada segura e de baixo custo para Lambdas de Auth e API no EKS"

  cors_configuration {
    allow_origins     = var.cors_allowed_origins
    allow_methods     = ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]
    allow_headers     = ["Content-Type", "Authorization"]
    allow_credentials = true
    max_age           = 300
  }
}

# ------------------------------------------------------------------------------
# 3. Lambda Authorizer (Payload 2.0 + Simple Response)
# ------------------------------------------------------------------------------
resource "aws_apigatewayv2_authorizer" "jwt" {
  api_id                            = aws_apigatewayv2_api.main.id
  authorizer_type                   = "REQUEST"
  authorizer_uri                    = data.aws_lambda_function.authorizer.invoke_arn
  name                              = "${var.project_name}-jwt-authorizer"
  authorizer_payload_format_version = "2.0"
  enable_simple_responses           = true
  identity_sources                  = ["$request.header.Authorization"]
  authorizer_result_ttl_in_seconds  = var.authorizer_cache_ttl_seconds
}

# ------------------------------------------------------------------------------
# 4. Integrações (Lambdas de Auth + Backend EKS)
# ------------------------------------------------------------------------------
resource "aws_apigatewayv2_integration" "login" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "AWS_PROXY"
  integration_uri        = data.aws_lambda_function.login.invoke_arn
  payload_format_version = "2.0"
  timeout_milliseconds   = 15000
}

resource "aws_apigatewayv2_integration" "refresh" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "AWS_PROXY"
  integration_uri        = data.aws_lambda_function.refresh.invoke_arn
  payload_format_version = "2.0"
  timeout_milliseconds   = 15000
}

resource "aws_apigatewayv2_integration" "eks" {
  api_id               = aws_apigatewayv2_api.main.id
  integration_type     = "HTTP_PROXY"
  integration_method   = "ANY"
  integration_uri      = local.eks_backend_url
  timeout_milliseconds = 29000

  # Sobrescreve headers com o contexto validado pela Lambda Authorizer (evita spoofing)
  request_parameters = {
    "overwrite:path"               = "$request.path"
    "overwrite:header.X-User-Id"   = "$context.authorizer.lambda.user_id"
    "overwrite:header.X-User-Role" = "$context.authorizer.lambda.role"
  }
}

resource "aws_apigatewayv2_integration" "eks_root" {
  api_id               = aws_apigatewayv2_api.main.id
  integration_type     = "HTTP_PROXY"
  integration_method   = "ANY"
  integration_uri      = "${local.eks_backend_url}/"
  timeout_milliseconds = 29000

  request_parameters = {
    "overwrite:header.X-User-Id"   = "$context.authorizer.lambda.user_id"
    "overwrite:header.X-User-Role" = "$context.authorizer.lambda.role"
  }
}

# ------------------------------------------------------------------------------
# 5. Rotas Públicas (Auth) e Rotas Protegidas (EKS)
# ------------------------------------------------------------------------------
resource "aws_apigatewayv2_route" "auth_login" {
  api_id             = aws_apigatewayv2_api.main.id
  route_key          = "POST /auth/login"
  target             = "integrations/${aws_apigatewayv2_integration.login.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "auth_refresh" {
  api_id             = aws_apigatewayv2_api.main.id
  route_key          = "POST /auth/refresh"
  target             = "integrations/${aws_apigatewayv2_integration.refresh.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "eks_proxy" {
  api_id             = aws_apigatewayv2_api.main.id
  route_key          = "ANY /{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.eks.id}"
  authorization_type = "CUSTOM"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_apigatewayv2_route" "eks_root" {
  api_id             = aws_apigatewayv2_api.main.id
  route_key          = "ANY /"
  target             = "integrations/${aws_apigatewayv2_integration.eks_root.id}"
  authorization_type = "CUSTOM"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

# ------------------------------------------------------------------------------
# 6. Permissões Mínimas (Least Privilege) para o API Gateway invocar as Lambdas
# ------------------------------------------------------------------------------
resource "aws_lambda_permission" "allow_apigw_login" {
  statement_id  = "AllowAPIGatewayInvokeLogin"
  action        = "lambda:InvokeFunction"
  function_name = data.aws_lambda_function.login.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.main.execution_arn}/*/*"
}

resource "aws_lambda_permission" "allow_apigw_refresh" {
  statement_id  = "AllowAPIGatewayInvokeRefresh"
  action        = "lambda:InvokeFunction"
  function_name = data.aws_lambda_function.refresh.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.main.execution_arn}/*/*"
}

resource "aws_lambda_permission" "allow_apigw_authorizer" {
  statement_id  = "AllowAPIGatewayInvokeAuthorizer"
  action        = "lambda:InvokeFunction"
  function_name = data.aws_lambda_function.authorizer.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.main.execution_arn}/authorizers/${aws_apigatewayv2_authorizer.jwt.id}"
}

# ------------------------------------------------------------------------------
# 7. Logs de Acesso (retenção curta = baixo custo) e Stage com Throttling
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "apigw_access_logs" {
  name              = "/aws/apigateway/${var.project_name}-http-api"
  retention_in_days = 7
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.main.id
  name        = "$default"
  auto_deploy = true

  depends_on = [
    aws_apigatewayv2_route.auth_login,
    aws_apigatewayv2_route.auth_refresh,
    aws_apigatewayv2_route.eks_proxy,
    aws_apigatewayv2_route.eks_root,
  ]

  # Proteção gratuita contra abuso/picos e sem detailed_metrics pago
  default_route_settings {
    detailed_metrics_enabled = false
    throttling_burst_limit   = var.default_throttling_burst_limit
    throttling_rate_limit    = var.default_throttling_rate_limit
  }

  # Throttling mais restrito nas rotas de autenticação (anti brute-force gratuito)
  route_settings {
    route_key                = "POST /auth/login"
    detailed_metrics_enabled = false
    throttling_burst_limit   = 10
    throttling_rate_limit    = 5
  }

  route_settings {
    route_key                = "POST /auth/refresh"
    detailed_metrics_enabled = false
    throttling_burst_limit   = 10
    throttling_rate_limit    = 5
  }

  # Logs estruturados sem gravar headers sensíveis (Authorization / Cookie)
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.apigw_access_logs.arn
    format = jsonencode({
      requestId        = "$context.requestId"
      ip               = "$context.identity.sourceIp"
      requestTime      = "$context.requestTime"
      httpMethod       = "$context.httpMethod"
      routeKey         = "$context.routeKey"
      status           = "$context.status"
      protocol         = "$context.protocol"
      responseLength   = "$context.responseLength"
      authorizerError  = "$context.authorizer.error"
      integrationError = "$context.integrationErrorMessage"
    })
  }
}
