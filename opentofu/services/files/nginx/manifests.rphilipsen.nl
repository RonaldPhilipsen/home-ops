# Flux reads the manifests here. The name also has the address of Zot in the
# cluster, so Flux uses the registry that answers.
server {
    http2 on;
    listen 443 ssl;
    server_name manifests.rphilipsen.nl;

    # Send a trace of each request to the OpenTelemetry agent on this host
    otel_trace on;
    otel_trace_context propagate;

    ssl_certificate /etc/nginx/tls/manifests.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/manifests.rphilipsen.nl/privkey.pem;

    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto https;

    location = /v2/ {
        proxy_pass http://127.0.0.1:5000;
    }
    location /v2/home-ops/manifests/ {
        proxy_pass http://127.0.0.1:5000;
    }
    location / {
        return 404;
    }
}
