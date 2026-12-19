# containerd asks a mirror for an image and names the original registry in ns
map $arg_ns $image_cache {
    default                     unknown;
    ""                          "";
    docker.io                   docker.io;
    ghcr.io                     ghcr.io;
    quay.io                     quay.io;
    registry.k8s.io             registry.k8s.io;
    cgr.dev                     cgr.dev;
    mirror.gcr.io               mirror.gcr.io;
    forgejo.ellis.link          forgejo.ellis.link;
    registry.erwanleboucher.dev registry.erwanleboucher.dev;
}

# Zot in the cluster copies the manifests from here, and it finds them in the
# list of repositories. Only the Kubernetes nodes get that list.
geo $registry_catalog_client {
    default     0;
    172.16.20.4 1;
    172.16.20.5 1;
    172.16.20.6 1;
}

server {
    http2 on;
    listen 443 ssl;
    server_name registry.rphilipsen.nl;

    # Send a trace of each request to the OpenTelemetry agent on this host
    otel_trace on;
    otel_trace_context propagate;

    ssl_certificate /etc/nginx/tls/registry.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/registry.rphilipsen.nl/privkey.pem;

    # Image layers have no useful size limit
    client_max_body_size 0;

    proxy_http_version 1.1;
    proxy_set_header Host $http_host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_request_buffering off;
    proxy_buffering off;
    proxy_read_timeout 900s;

    if ($image_cache = unknown) {
        return 404;
    }
    # Zot stores the images of ghcr.io under /v2/ghcr.io/
    if ($image_cache) {
        rewrite ^/v2/(.+)$ /v2/$image_cache/$1 break;
    }

    # Only the registry API that clients use to pull and push images. The web
    # interface, the metrics and the extensions of Zot get a 404.
    location = /v2/ {
        proxy_pass http://127.0.0.1:5000;
    }
    location ~ ^/v2/[^_/][^?]*/(manifests|blobs|tags|referrers)/ {
        proxy_pass http://127.0.0.1:5000;
    }
    location = /v2/_catalog {
        if ($registry_catalog_client = 0) {
            return 404;
        }
        proxy_pass http://127.0.0.1:5000;
    }
    location / {
        return 404;
    }
}

# The Actions runner in the cluster may connect to this port only. It also runs
# code from public pull requests, so this port serves nothing but the manifests.
server {
    http2 on;
    listen 8443 ssl;
    server_name registry.rphilipsen.nl;

    # Send a trace of each request to the OpenTelemetry agent on this host
    otel_trace on;
    otel_trace_context propagate;

    ssl_certificate /etc/nginx/tls/registry.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/registry.rphilipsen.nl/privkey.pem;

    client_max_body_size 50m;

    proxy_http_version 1.1;
    proxy_set_header Host registry.rphilipsen.nl;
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
