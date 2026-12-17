# Authelia OAuth2 Secrets

## Populate Secrets for a New App

Each app has its own 1Password item, `<app>-oidc`, in the vault `Kubernetes`. The app reads the client ID and the secret from it. Authelia reads the client ID and the hash of the secret.

Use the following script to make the secrets and the item for a new app:

```fish
# Set the application name
set APP AUTOBRR_TEST
set AUTHELIA podman run --rm docker.io/authelia/authelia:latest authelia

# Generate a client ID
set CLIENT_ID ($AUTHELIA crypto rand --length 72 --charset rfc3986 | string replace 'Random Value: ' '')

# Generate the client secret and its hash
set OUTPUT ($AUTHELIA crypto hash generate pbkdf2 --random --random.length 64 --random.charset alphanumeric)
set CLIENT_SECRET (string replace -f 'Random Password: ' '' $OUTPUT)
set CLIENT_SECRET_HASH (string replace -f 'Digest: ' '' $OUTPUT)

# Store the credentials in 1Password
op item create --vault Kubernetes --category 'Secure Note' --title (string lower $APP)-oidc \
    "$APP"_OAUTH_CLIENT_ID[password]="$CLIENT_ID" \
    "$APP"_OAUTH_CLIENT_SECRET[password]="$CLIENT_SECRET" \
    "$APP"_OAUTH_CLIENT_SECRET_HASH[password]="$CLIENT_SECRET_HASH"
```

Then add the item to `app/externalsecret.yaml`, and the client to `app/config/configuration.yaml` with the hash as `client_secret`.

Some apps have a client secret that External Secrets generates in the cluster. For those, `app/client-hashes.yaml` makes the hash. If such an app gets a new secret, delete the Secret `authelia-client-hashes`, and External Secrets makes new hashes.

## A User Lost Every Second Factor

A user who has a second factor must use it before they can add or remove one. A code from the email is not enough. If the user lost every second factor, an administrator removes the old ones with the Authelia command line. First make sure that the request really comes from the user.

```fish
set LOST_USER username

# The authenticator app
kubectl -n security exec deploy/authelia -c main -- authelia storage user totp delete $LOST_USER

# All security keys and passkeys
kubectl -n security exec deploy/authelia -c main -- authelia storage user webauthn delete $LOST_USER --all
```

A command gives an error if the user does not have that type. Ignore it.

The user then logs in with the password at `https://auth.rphilipsen.nl` and registers a new second factor. Authelia sends a code to their email address for this. Until then, the password and the mailbox are enough to register one, so the user must do this immediately.

If email does not work, make the authenticator app registration yourself. The command shows a secret URI. Give it to the user in a safe way:

```fish
kubectl -n security exec deploy/authelia -c main -- authelia storage user totp generate $LOST_USER --force
```

## Reach LLDAP When Authelia Is Down

LLDAP is the user directory of Authelia. Its web page, `https://ldap.rphilipsen.nl`, needs an Authelia login from a member of `lldap_admin`. If Authelia is down, or no administrator can log in, the gateway refuses every request to that page.

`kubectl` does not use Authelia or the gateway, so it still works:

```fish
kubectl -n security port-forward service/lldap 17170:17170
```

Open `http://localhost:17170` and log in as `admin`. The password is `LLDAP_ADMIN_PASSWORD` in the 1Password item `lldap`, in the vault `Kubernetes-admin`.
