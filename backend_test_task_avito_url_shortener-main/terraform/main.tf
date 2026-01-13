terraform {
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "~> 0.150"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
  required_version = ">= 1.0"

  # Укажем, где искать провайдеры
  provider_installation {
    filesystem_mirror {
      path    = ".terraform/plugins"
      include = ["yandex-cloud/yandex"]
    }
    direct {
      exclude = ["yandex-cloud/yandex"]
    }
  }
}

# Укажите ваш cloud_id и folder_id
provider "yandex" {
  cloud_id  = var.cloud_id
  folder_id = var.folder_id
  zone      = "ru-central1-a"
  token     = var.token 
}

provider "random" {}

# --- VPC ---
# resource "yandex_vpc_network" "app-network" {
#   name = "app-network"
# }

# resource "yandex_vpc_subnet" "app-subnet-a" {
#   name           = "app-subnet-a"
#   zone           = "ru-central1-a"
#   network_id     = yandex_vpc_network.app-network.id
#   v4_cidr_blocks = ["10.1.0.0/24"]
# }

# resource "yandex_vpc_subnet" "app-subnet-b" {
#   name           = "app-subnet-b"
#   zone           = "ru-central1-b"
#   network_id     = yandex_vpc_network.app-network.id
#   v4_cidr_blocks = ["10.2.0.0/24"]
# }

# Используем существующую сеть
data "yandex_vpc_network" "existing" {
  name = "project-network"
}

data "yandex_vpc_subnet" "existing" {
  name = "project-subnet"
}

# --- Security Group ---
resource "yandex_vpc_security_group" "app-sg" {
  name        = "app-sg"
  description = "Security group for app and db"
  network_id  = data.yandex_vpc_network.existing.id 

  # Разрешить HTTP (порт 80) извне
  ingress {
    protocol       = "TCP"
    description    = "Allow HTTP"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 80
  }

  # Разрешить HTTPS (порт 443) извне
  ingress {
    protocol       = "TCP"
    description    = "Allow HTTPS"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 443
  }

  # Разрешить SSH (порт 22) извне
  ingress {
    protocol       = "TCP"
    description    = "Allow SSH"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 22
  }

  # Разрешить PostgreSQL (порт 5432) внутри сети (для доступа с других ВМ или функций, если нужно)
  ingress {
    protocol       = "TCP"
    description    = "Allow PostgreSQL within VPC"
    v4_cidr_blocks = ["10.1.0.0/16"] # Диапазон вашей сети
    port           = 5432
  }

  # Разрешить все исходящие соединения
  egress {
    protocol       = "ANY"
    description    = "Allow all egress"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

# --- Service Account для Compute Cloud и других ресурсов ---
resource "yandex_iam_service_account" "app-sa" {
  name        = "app-sa"
  description = "Service account for the application and related resources"
}

# --- IAM Roles для Service Account ---
resource "yandex_resourcemanager_folder_iam_member" "app-sa-editor" {
  folder_id = var.folder_id
  member    = "serviceAccount:${yandex_iam_service_account.app-sa.id}"
  role      = "editor" # Для создания и управления ресурсами
}

resource "yandex_resourcemanager_folder_iam_member" "app-sa-storage" {
  folder_id = var.folder_id
  member    = "serviceAccount:${yandex_iam_service_account.app-sa.id}"
  role      = "storage.editor" # Для доступа к Object Storage
}

# --- Container Registry ---
resource "yandex_container_registry" "app-registry" {
  name      = "app-registry"
  folder_id = var.folder_id
}

# --- Object Storage Bucket ---
resource "yandex_storage_bucket" "app-bucket" {
  bucket = "my-app-static-files-${random_string.suffix.result}" # Уникальное имя
  acl    = "public-read" # Или private, в зависимости от нужд
  # Для доступа к бакету из приложения, используйте IAM-роли для сервисного аккаунта
  folder_id = var.folder_id
}

# --- Random String для уникальности имён ---
resource "random_string" "suffix" {
  length  = 8
  special = false
  upper   = false
}

# --- Yandex Message Queue (YMQ) ---
resource "yandex_message_queue" "analytics-queue" {
  name                      = "analytics-queue"
  visibility_timeout_seconds = 30
  message_retention_seconds  = 1209600 # 14 дней
}

# --- Cloud Function ---
# resource "yandex_function" "click-analytics" {
#   name               = "click-analytics"
#   description        = "Function to process click analytics"
#   runtime            = "python312"
#   entrypoint         = "main.handler" # Точка входа в вашем коде
#   memory             = "128"                     
#   execution_timeout  = "10"                      
#   user_hash          = "terraform-deploy"  
#   service_account_id = yandex_iam_service_account.app-sa.id

  # Укажите путь к ZIP-архиву с кодом функции
  # content {
  #   zip_filename = "path/to/your/function/code.zip" # Укажите путь к архиву с кодом функции
  # }

  # environment {
  #   # Переменные окружения для функции
  #   # OBJECT_STORAGE_BUCKET = yandex_storage_bucket.app-bucket.bucket
  # }
#}

# --- Application Load Balancer (ALB) ---
resource "yandex_alb_load_balancer" "app-lb" {
  name       = "app-lb"
  network_id = data.yandex_vpc_network.existing.id
  folder_id  = var.folder_id

  allocation_policy {
    location {
      zone_id   = "ru-central1-a"
      subnet_id = data.yandex_vpc_subnet.existing.id
    }
    location {
      zone_id   = "ru-central1-a"
      subnet_id = data.yandex_vpc_subnet.existing.id
    }
  }

  listener {
    name = "http-listener"
    endpoint {
      address {
        external_ipv4_address {
        }
      }
      ports = [80, 443]
    }

    http {
      handler {
        http_router_id = yandex_alb_http_router.app-router.id
      }
    }
  }
}

# --- HTTP Router для ALB ---
resource "yandex_alb_http_router" "app-router" {
  name      = "app-router"
  folder_id = var.folder_id
}

# --- Virtual Host для Router ---
resource "yandex_alb_virtual_host" "app-vhost" {
  name           = "app-vhost"
  http_router_id = yandex_alb_http_router.app-router.id
  
  route {
    name = "app-route"
    http_route {
      http_route_action {
        backend_group_id = yandex_alb_backend_group.app-backend-group.id
        timeout = "3s"
      }
    }
  }
}

# --- Backend Group для ALB ---
resource "yandex_alb_backend_group" "app-backend-group" { 
  name      = "app-backend-group"
  folder_id = var.folder_id
 
  http_backend {
    name = "app-backend"
    weight = 1
    port             = 80 
    target_group_ids = [yandex_compute_instance_group.app-ig.application_load_balancer[0].target_group_id]

    healthcheck {
      timeout   = "2s"    # ← ДОБАВИТЬ
      interval  = "5s"    # ← ДОБАВИТЬ
      http_healthcheck {
        path = "/health"
      }
    }
  }
}

# --- Instance Group (для масштабирования ВМ) ---
resource "yandex_compute_instance_group" "app-ig" {
  name               = "app-ig"
  folder_id          = var.folder_id
  service_account_id = yandex_iam_service_account.app-sa.id

  deploy_policy {
    max_unavailable = 1
    max_expansion   = 0
  }

  allocation_policy {
    zones = ["ru-central1-a"]
  }

  # Шаблон ВМ
  instance_template {
    platform_id = "standard-v3"
    # zone_ids    = ["ru-central1-a", "ru-central1-b"] # Распределение по зонам

    resources {
      cores  = 2
      memory = 4
    }

    boot_disk {
      initialize_params {
        image_id = "fd8vmcue7aajpmeo39kk" # Ubuntu 22.04 LTS
        size     = 10
      }
    }

    network_interface {
      subnet_ids = [data.yandex_vpc_subnet.existing.id] # Подсети
      nat        = true
      security_group_ids = [yandex_vpc_security_group.app-sg.id]
    }

    # Привязываем Security Group
    # security_group_ids = [yandex_vpc_security_group.app-sg.id]

    network_settings {
      type = "STANDARD"
      #security_group_ids = [yandex_vpc_security_group.app-sg.id]
    }

    # SSH ключ
    # cloud-init скрипт для установки Docker, Docker Compose и запуска приложения
    # ВАЖНО: Скрипт теперь использует templatefile
    metadata = {
      user-data = templatefile("${path.module}/cloud-init.tmpl", {
        registry_id = var.registry_id})
      ssh-keys = "ubuntu:${file("C:/Users/davyd/.ssh/id_rsa.pub")}" # Путь к вашему публичному ключу
    }
  }

  # Масштабирование
  scale_policy {
    fixed_scale {
      size = 2 # Количество ВМ в группе
    }
  }

  # Загрузка ALB
  #load_balancer {
  #  target_group_name = "app-target-group"
  #}

  application_load_balancer {
    target_group_name = "app-target-group"
  }
}

# --- Variables ---
variable "cloud_id" {
  description = "Yandex Cloud ID"
  type        = string
}

variable "folder_id" {
  description = "Yandex Cloud Folder ID"
  type        = string
}

variable "registry_id" {
  description = "Yandex Container Registry ID"
  type        = string
}

variable "token" {
  description = "Yandex Cloud OAuth token"
  type        = string
  sensitive   = true
}

# --- Outputs ---
#  output "app_lb_external_ip" {
#    value = yandex_alb_load_balancer.app-lb.status.0.external_ipv4_address[0].address
#  }
