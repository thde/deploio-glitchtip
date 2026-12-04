# glitchtip

This project allows to deploy [GlitchTip](https://glitchtip.com/), a self-hosted error tracker that speaks the Sentry protocol, on [deplo.io](https://docs.nine.ch/docs/deplo-io/dockerfile-build/). It automatically configures the database and Key-Value Store from the credentials Deploio [injects for attached services](https://docs.nine.ch/docs/deplo-io/configuration/deploio-connecting-to-services/).

## Deploy

Requires [`nctl`](https://docs.nine.ch/docs/nctl/) and a fork or copy of this repository Deploio can access.

1. Log in, then create a project and make it the default for the following commands:

   ```sh
   nctl auth login
   nctl create project glitchtip --wait
   nctl auth set-project glitchtip
   ```

2. Create a PostgreSQL database:

   ```sh
   nctl create postgresdatabase glitchtip --wait
   ```

3. Optionally, create a Key-Value Store. Without one, GlitchTip keeps its task queue, cache and sessions in PostgreSQL, which is enough for small installations. GlitchTip uses it as a task queue, so it must not evict keys:

   ```sh
   nctl create keyvaluestore glitchtip --max-memory-policy=noeviction --wait
   ```

4. Optionally, [create an S3 bucket](#s3-storage) for uploaded files.

5. Create the application and attach the services. Leave out `--service=kvs=...` without a Key-Value Store:

   ```sh
   nctl create application glitchtip \
     --git-url=https://github.com/thde/deploio-glitchtip.git \
     --build-type=dockerfile \
     --service=db=postgresdatabase/glitchtip \
     --service=kvs=keyvaluestore/glitchtip \
     --sensitive-env="SECRET_KEY=$(openssl rand -hex 32)"
   ```

   [`.deploio.yaml`](.deploio.yaml) sets the deploy job, which runs the migrations, and the health probe.

6. Get the app's URL. It is also listed in the `HOSTS` column of `nctl get application glitchtip`:

   ```sh
   nctl get application glitchtip -o json | jq -r '.status.atProvider.defaultURLs[0]'
   ```

7. Set it as the public URL, used in DSNs and emails. The entrypoint also restricts `ALLOWED_HOSTS` to its host:

   ```sh
   nctl update application glitchtip --env='GLITCHTIP_DOMAIN=https://<app-host>'
   ```

8. Open the URL and register. The first user to register creates the first organization. Then turn off registration:

   ```sh
   nctl update application glitchtip --env='ENABLE_USER_REGISTRATION=false'
   ```

   To create a Django superuser instead, run `createsuperuser` through the entrypoint, which sets the database settings:

   ```sh
   nctl exec application glitchtip -- entrypoint.sh ./manage.py createsuperuser
   ```

## S3 storage

Without S3, GlitchTip stores uploaded files (source maps, debug files) on the app's disk, which Deploio discards on every restart and does not share between replicas. With a bucket, the entrypoint also turns on cold storage: events older than 30 days (`GLITCHTIP_EVENT_HOT_DAYS`) move from PostgreSQL to the bucket, which keeps the database below the 10 GB limit of single databases. Use [Nine Object Storage](https://docs.nine.ch/docs/object-storage/) instead:

1. Create a bucket user and a bucket it can write to, in the same location:

   ```sh
   nctl create bucketuser glitchtip --location=nine-es34 --wait
   nctl create bucket glitchtip --location=nine-es34 --permissions=writer=glitchtip --wait
   ```

   Bucket names are global: pick another one if `glitchtip` is taken, and use it below.

2. Pass the bucket and credentials to the application:

   ```sh
   nctl update application glitchtip \
     --env='AWS_STORAGE_BUCKET_NAME=glitchtip;AWS_S3_ENDPOINT_URL=https://es34.objects.nineapis.ch;AWS_DEFAULT_REGION=us-east-1' \
     --sensitive-env="AWS_ACCESS_KEY_ID=$(nctl get bucketuser glitchtip --print-access-key);AWS_SECRET_ACCESS_KEY=$(nctl get bucketuser glitchtip --print-secret-key)"
   ```

   For a bucket in `nine-cz42`, use `https://cz42.objects.nineapis.ch`. Nine's S3 region is always `us-east-1`.

## Configuration

The entrypoint uses these environment variables:

| Variable                  | Description                                                                                                                                                                                                            |
| ------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DATABASE_URL`            | Database URI. If set, it is used as is and the injected service credentials are ignored.                                                                                                                               |
| `GLITCHTIP_DB_SERVICE`    | Reference name of the database service to use (`db` in `--service=db=...`). Only needed when more than one database is attached.                                                                                       |
| `GLITCHTIP_DB_NAME`       | Database name to append to the DSN. Needed for Business tier instances (`postgres`), whose DSN only points at the server. The database must already exist on the instance.                                             |
| `VALKEY_URL`              | Valkey URI. If set, it is used as is and the injected service credentials are ignored. Set it empty to use PostgreSQL even with a Key-Value Store attached.                                                            |
| `GLITCHTIP_KVS_SERVICE`   | Reference name of the Key-Value Store service to use (`kvs` in `--service=kvs=...`). Only needed when more than one Key-Value Store is attached.                                                                       |
| `DATABASE_SSLMODE`        | TLS mode used when Nine injects a CA certificate for the database. Defaults to `verify-ca`: Nine's certificates are issued for `PostgreSQL`, not the hostname, so `verify-full` fails.                                 |
| `ALLOWED_HOSTS`           | Hostnames GlitchTip answers to. Defaults to the host of `GLITCHTIP_DOMAIN`, or `*` without it. The pod IP is always allowed, for health probes.                                                                        |
| `GLITCHTIP_ENABLE_DUCKDB` | Cold storage. Defaults to `true` when `AWS_STORAGE_BUCKET_NAME` or `GLITCHTIP_COLD_STORAGE_BUCKET` is set, otherwise `false`: without a bucket, GlitchTip would delete events after 30 days instead of archiving them. |

GlitchTip binds to `$PORT`, which Deploio sets. Any other [GlitchTip setting](https://glitchtip.com/documentation/install#configuration) can be set as an environment variable, for example `EMAIL_URL` and `DEFAULT_FROM_EMAIL` to send emails.

GlitchTip 7 runs the web server, task worker and scheduler in one process, so there is no worker job: scale by adding replicas. Migrations run in the deploy job, and `SKIP_INIT=true` keeps the app from running them on start.

The image changes these GlitchTip defaults:

| Variable                  | Value       | Why                                                                                                                     |
| ------------------------- | ----------- | ----------------------------------------------------------------------------------------------------------------------- |
| `GLITCHTIP_ENABLE_UPTIME` | `false`     | Uptime checks run every second. Set `true` to use uptime monitoring.                                                    |
| `DATABASE_POOL_MAX_SIZE`  | `5`         | Single databases allow 20 connections: 2 replicas plus 1 during a rollout use 15. Raise it for Business tier databases. |
| `DATABASE_POOL_MIN_SIZE`  | `1`         | Keeps idle replicas from holding connections.                                                                           |
| `DATABASE_SSLMODE`        | `verify-ca` | Nine's database certificates are issued for `PostgreSQL`, not the hostname, so `verify-full` fails.                     |

[`.deploio.yaml`](.deploio.yaml) sets the size to `standard-1` (1 GiB), since cold storage archival alone can take 400–500 MB.

To use a different GlitchTip release, change the image tag in the `Dockerfile`.

## Single sign-on

GlitchTip has no setting for OpenID Connect providers: create one in the database. For example, with PKCE:

```sh
nctl exec application glitchtip -- entrypoint.sh ./manage.py shell -c '
from allauth.socialaccount.models import SocialApp
SocialApp.objects.create(
    provider="openid_connect", provider_id="<id>", name="<button label>",
    client_id="<client-id>", secret="<client-secret>",
    settings={"server_url": "<issuer-url>", "oauth_pkce_enabled": True},
)'
```

The redirect URI is `https://<app-host>/accounts/oidc/<id>/login/callback/`.

Users can still set a password in their account settings and log in with it, bypassing the provider and its MFA. To prevent this, set `GLITCHTIP_SSO_ONLY=true`: no password is checked anymore, including for Django admin. The login form stays visible, but rejects every password.

## Limitations

GlitchTip's install docs require `max_locks_per_transaction = 512` in PostgreSQL. Whether Nine's managed databases set or allow this is unverified.
