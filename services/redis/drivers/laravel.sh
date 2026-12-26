# How Laravel talks to Redis.
# shellcheck shell=bash
# Self-contained: redis is the only cache, so a shared body would have exactly
# one caller. Extract one when a second cache arrives.
service_driver_apply() {
  # predis, not the phpredis extension: a composer package needs no build stage.
  composer require predis/predis --no-interaction || return 1

  write_env_lines .env.example \
    "REDIS_CLIENT=predis" \
    "REDIS_HOST=cache" \
    "REDIS_PORT=6379" \
    "REDIS_PASSWORD=app" \
    "CACHE_STORE=redis" \
    "SESSION_DRIVER=redis" \
    "QUEUE_CONNECTION=redis" ||
    return 1
}

service_driver_dockerfile() {
  :
}

# REDIS_PASSWORD already reaches the container through compose.yaml's env_file.
# The rest must be set here: .env.example reaches no deployed stack, and
# Laravel's own defaults are the database stores and the phpredis extension
# the image does not have.
service_driver_compose_env() {
  printf '%s\n' \
    'REDIS_HOST: cache' \
    'REDIS_CLIENT: predis' \
    'CACHE_STORE: redis' \
    'SESSION_DRIVER: redis' \
    'QUEUE_CONNECTION: redis'
}

# a cache has no schema to migrate — printing nothing keeps the migrate
# service absent from a project that selected only a cache.
service_driver_compose_migrate() {
  :
}
