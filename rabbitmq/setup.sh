#!/bin/sh
# Creates RabbitMQ users for the services through the management API.
# Idempotent: PUT replaces a user and its permissions with the same values.
set -eu

api=http://rabbitmq:15672/api
admin="admin:${RABBITMQ_ADMIN_PASSWORD}"

put() {
  curl --fail-with-body --silent --show-error --user "$admin" \
    --header 'content-type: application/json' --request PUT --data "$2" "$api/$1"
  echo "PUT $1"
}

# Redirect only declares the exchange and publishes to it.
put users/redirect "{\"password\":\"${RABBITMQ_REDIRECT_PASSWORD}\",\"tags\":\"\"}"
put permissions/%2F/redirect '{"configure":"^link\\.events$","write":"^link\\.events$","read":"^$"}'

# Link declares the exchange, its queue, dead-letter exchange and queue, and consumes.
put users/link "{\"password\":\"${RABBITMQ_LINK_PASSWORD}\",\"tags\":\"\"}"
put permissions/%2F/link '{"configure":"^(link\\.events|link-service\\.visits.*)$","write":"^(link\\.events|link-service\\.visits.*)$","read":"^(link\\.events|link-service\\.visits.*)$"}'
