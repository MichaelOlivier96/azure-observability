variable "name_prefix" {
  type        = string
  description = "Prefix applied to network resource names"
}

variable "location" {
  type        = string
  description = "Azure region for network resources"
}

variable "vnet_address_space" {
  type        = list(string)
  description = "CIDR address space for the Virtual Network"
}

variable "public_subnet_prefix" {
  type        = list(string)
  description = "CIDR prefix for the public web subnet"
}

variable "private_subnet_prefix" {
  type        = list(string)
  description = "CIDR prefix for the private delegated database subnet"
}

variable "db_port" {
  type        = number
  description = "TCP port used by PostgreSQL"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to all network resources"
}
