bucket = "reminders-tfstate-replace-me"
key    = "reminders/prod/terraform.tfstate"
region = "ru-central1"

endpoints = {
  s3       = "https://storage.yandexcloud.net"
  dynamodb = "https://docapi.serverless.yandexcloud.net/ru-central1/FOLDER_DATABASE_ID/DATABASE_ID"
}

dynamodb_table              = "terraform-locks"
skip_region_validation      = true
skip_credentials_validation = true
skip_requesting_account_id  = true
skip_metadata_api_check     = true
skip_s3_checksum            = true
use_path_style              = true
