resource "azurerm_public_ip" "web" {
  name                = "${var.name_prefix}-web-pip"
  location            = var.location
  resource_group_name = var.rg_name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_network_interface" "web" {
  name                = "${var.name_prefix}-web-nic"
  location            = var.location
  resource_group_name = var.rg_name
  tags                = var.tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.web.id
  }
}

resource "azurerm_linux_virtual_machine" "web" {
  name                            = "${var.name_prefix}-web-vm"
  location                        = var.location
  resource_group_name             = var.rg_name
  size                            = var.vm_size
  admin_username                  = var.admin_username
  disable_password_authentication = true
  network_interface_ids = [
    azurerm_network_interface.web.id,
  ]
  tags = var.tags

  identity {
    type = "SystemAssigned"
  }

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  custom_data = base64encode(<<-EOF
    #!/bin/bash
    set -euo pipefail
    apt-get update -y
    apt-get install -y nginx postgresql-client netcat-openbsd

    cat <<HTML > /var/www/html/index.html
    <h1>Two-Tier Web Server</h1>
    <p>DB Target: ${var.db_fqdn}:${var.db_port}</p>
    HTML

    cat <<'NGINX' > /etc/nginx/conf.d/json_logging.conf
    log_format json_access escape=json '{"time":"$time_iso8601","remote_addr":"$remote_addr","method":"$request_method","uri":"$uri","status":$status,"request_time":$request_time,"bytes_sent":$bytes_sent}';
    NGINX

    cat <<'NGINX' > /etc/nginx/sites-available/default
    server {
        listen 80 default_server;
        listen [::]:80 default_server;

        root /var/www/html;
        index index.html;
        server_name _;

        access_log /var/log/nginx-json/access.log json_access;

        location / {
            try_files $uri $uri/ =404;
        }

        location = /healthz {
            default_type application/json;
            return 200 '{"status":"healthy"}\n';
        }

        location = /simulate-500 {
            default_type application/json;
            return 500 '{"status":"simulated_error"}\n';
        }
    }
    NGINX

    mkdir -p /var/log/nginx-json
    chown www-data:adm /var/log/nginx-json
    chmod 0755 /var/log/nginx-json
    touch /var/log/nginx-json/access.log
    chown www-data:adm /var/log/nginx-json/access.log
    chmod 0644 /var/log/nginx-json/access.log

    cat <<'LOGROTATE' > /etc/logrotate.d/nginx-json
    /var/log/nginx-json/access.log {
        daily
        missingok
        rotate 7
        compress
        delaycompress
        notifempty
        create 0644 www-data adm
        sharedscripts
        postrotate
            invoke-rc.d nginx rotate >/dev/null 2>&1 || true
        endscript
    }
    LOGROTATE

    nginx -t
    systemctl enable --now nginx
    systemctl reload nginx
  EOF
  )
}
