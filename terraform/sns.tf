# -----------------------------------------------------------------------------
# SNS topic used to notify the human support team about new tickets.
#
# The `create_ticket` Lambda (../lambdas/create_ticket) publishes to this topic
# after creating a Jira ticket. Each email subscriber receives the ticket details.
#
# NOTE: AWS sends a confirmation email to every subscribed address. The
# subscriber must click "Confirm subscription" before notifications are delivered.
# -----------------------------------------------------------------------------

resource "aws_sns_topic" "ticket_notifications" {
  name = var.sns_topic_name
}

# One email subscription per address in var.notification_emails.
resource "aws_sns_topic_subscription" "email" {
  for_each = toset(var.notification_emails)

  topic_arn = aws_sns_topic.ticket_notifications.arn
  protocol  = "email"
  endpoint  = each.value
}

# Allows publishing to the topic. It is attached to the ticket Lambda's
# execution role in lambda.tf.
data "aws_iam_policy_document" "sns_publish" {
  statement {
    sid       = "PublishTicketNotifications"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.ticket_notifications.arn]
  }
}

resource "aws_iam_policy" "sns_publish" {
  name        = "${var.sns_topic_name}-publish"
  description = "Allows publishing to the IT helpdesk ticket notification SNS topic"
  policy      = data.aws_iam_policy_document.sns_publish.json
}
