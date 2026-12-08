# The provider talks to the 1Password desktop app. OP_ACCOUNT names the account.
provider "onepassword" {}

# Ephemeral values are never in the plan or the state
ephemeral "onepassword_item" "pihole" {
  vault = "Kubernetes"
  title = "pihole"
}

# In the Kubernetes vault, because Authelia needs the same client secret
ephemeral "onepassword_item" "zot" {
  vault = "Kubernetes"
  title = "zot"
}

# Not in the Kubernetes vault, because the cluster can read that vault
ephemeral "onepassword_item" "nas" {
  vault = "Personal"
  title = "nas"
}

locals {
  pihole_fields = merge([
    for section in ephemeral.onepassword_item.pihole.section : {
      for field in section.field : field.label => field.value
    }
  ]...)
}
