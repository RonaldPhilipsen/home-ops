

upstream s3_backend {
  # If you have a garage instance locally.
  server 127.0.0.1:3900;
}

server {
    http2 on;
    listen 443 ssl;
    server_name *.s3.rphilipsen.nl s3.rphilipsen.nl;

    ssl_certificate /etc/nginx/tls/s3.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/s3.rphilipsen.nl/privkey.pem;

    location / {
        proxy_pass http://s3_backend;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header Host $http_host;
        # Disable buffering to a temporary file.
        proxy_max_temp_file_size 0;
    }
}
