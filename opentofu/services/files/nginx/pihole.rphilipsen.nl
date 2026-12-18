# Redirect HTTP → HTTPS
server {
    listen 80;
    server_name pihole.rphilipsen.nl;

    # Send a trace of each request to the OpenTelemetry agent on this host
    otel_trace on;
    otel_trace_context propagate;
    return 301 https://$host$request_uri;
}

server {
    http2 on;
    listen 443 ssl;
    server_name pihole.rphilipsen.nl;

    # Send a trace of each request to the OpenTelemetry agent on this host
    otel_trace on;
    otel_trace_context propagate;

    ssl_certificate /etc/nginx/tls/pihole.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/pihole.rphilipsen.nl/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:81;
        proxy_http_version 1.1;

        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port 443;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;

        proxy_redirect http://127.0.0.1:444/ https://pihole.rphilipsen.nl/;
        proxy_redirect https://127.0.0.1:444/ https://pihole.rphilipsen.nl/;

        # Pi-hole admin UI behaves better with these
        proxy_buffering off;
    }
}
