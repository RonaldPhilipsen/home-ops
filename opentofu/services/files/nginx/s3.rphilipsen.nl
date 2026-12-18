

upstream s3_backend {
  # If you have a garage instance locally.
  server 127.0.0.1:3900;
}

server {
    http2 on;
    listen 443 ssl;
    server_name *.s3.rphilipsen.nl s3.rphilipsen.nl;

    # Send a trace of each request to the OpenTelemetry agent on this host
    otel_trace on;
    otel_trace_context propagate;

    ssl_certificate /etc/nginx/tls/s3.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/s3.rphilipsen.nl/privkey.pem;

    location / {
        proxy_pass http://s3_backend;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header Host $http_host;
        # Pass uploads and downloads straight through. nginx would otherwise
        # write each upload, and so every backup, to a temporary file on the eMMC.
        client_max_body_size 0;
        # Without HTTP/1.1, nginx still buffers chunked uploads
        proxy_http_version 1.1;
        proxy_request_buffering off;
        proxy_max_temp_file_size 0;
    }
}
