resource "azurerm_federated_identity_credential" "cred" {
  name                      = var.name
  audience                  = [var.audience_name]
  issuer                    = var.issuer_url
  user_assigned_identity_id = var.user_assigned_identity_id
  subject                   = var.subject
}
