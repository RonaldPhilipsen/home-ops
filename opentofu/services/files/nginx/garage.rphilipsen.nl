upstream admin_backend {
  server 127.0.0.1:3903;
}

server {
    http2 on;
    listen 443 ssl;
    
    server_name garage.rphilipsen.nl;

    ssl_certificate /etc/nginx/tls/garage.rphilipsen.nl/fullchain.pem;
    ssl_certificate_key /etc/nginx/tls/garage.rphilipsen.nl/privkey.pem;

    location / {
        proxy_pass http://admin_backend;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header Host $host;
    }
}
