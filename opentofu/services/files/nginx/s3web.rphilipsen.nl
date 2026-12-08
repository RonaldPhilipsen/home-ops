upstream web_backend {
  server 127.0.0.1:3902;
}

server {
    http2 on;
    listen 443 ssl;
    
    server_name s3web.rphilipsen.nl;

    ssl_certificate /etc/nginx/tls/s3web.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/s3web.rphilipsen.nl/privkey.pem;

    location / {
        proxy_pass http://web_backend;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header Host $host;
    }
}
