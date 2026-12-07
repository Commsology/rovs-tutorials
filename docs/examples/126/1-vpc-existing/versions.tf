terraform {
  required_version = ">= 1.3"
  required_providers {
    ibm = {
      source  = "IBM-Cloud/ibm"
      version = "~> 1.71"
    }
  }
}

# The API key comes from the IC_API_KEY environment variable.
provider "ibm" {
  region = var.region
}
