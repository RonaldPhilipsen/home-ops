# Authelia OAuth2 Secrets

## Populate Secrets for a New App

Use the following script to generate and store OAuth2 secrets for a new application:

```fish
# Set the application name
set APP AUTOBRR_TEST

# Generate a client ID
set CLIENT_ID (podman run --rm docker.io/authelia/authelia:latest authelia crypto rand --length 72 --charset rfc3986 | awk '{print $3}')

# Generate client secret and hash
set CLIENT_SECRET_OUTPUT (podman run docker.io/authelia/authelia:latest authelia crypto hash generate argon2 --random --random.length 64 --random.charset alphanumeric)

# Extract CLIENT_SECRET and CLIENT_SECRET_HASH
set CLIENT_SECRET (echo $CLIENT_SECRET_OUTPUT | grep "Random Password" | cut -d ' ' -f 3)
set CLIENT_SECRET_HASH (echo $CLIENT_SECRET_OUTPUT | awk -F'Digest: ' '/Digest/ {print $2}' | xargs)

# Store credentials in 1Password
op item edit authelia "$APP"_OAUTH_CLIENT_ID="$CLIENT_ID"
op item edit authelia "$APP"_OAUTH_CLIENT_SECRET="$CLIENT_SECRET"
op item edit authelia "$APP"_OAUTH_CLIENT_SECRET_HASH="$CLIENT_SECRET_HASH"
```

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
