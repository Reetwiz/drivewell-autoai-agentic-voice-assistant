output "tables" {
  value = {
    customers     = { name = aws_dynamodb_table.customers.name, arn = aws_dynamodb_table.customers.arn }
    vehicles      = { name = aws_dynamodb_table.vehicles.name, arn = aws_dynamodb_table.vehicles.arn }
    services      = { name = aws_dynamodb_table.services.name, arn = aws_dynamodb_table.services.arn }
    recalls       = { name = aws_dynamodb_table.recalls.name, arn = aws_dynamodb_table.recalls.arn }
    jobs          = { name = aws_dynamodb_table.jobs.name, arn = aws_dynamodb_table.jobs.arn }
    appointments  = { name = aws_dynamodb_table.appointments.name, arn = aws_dynamodb_table.appointments.arn }
    sessions      = { name = aws_dynamodb_table.sessions.name, arn = aws_dynamodb_table.sessions.arn }
    call_outcomes = { name = aws_dynamodb_table.call_outcomes.name, arn = aws_dynamodb_table.call_outcomes.arn }
    call_metrics  = { name = aws_dynamodb_table.call_metrics.name, arn = aws_dynamodb_table.call_metrics.arn }
  }
}
