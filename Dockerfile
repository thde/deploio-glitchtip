FROM glitchtip/glitchtip:7.0.0

# Migrations run in the deploy job (see .deploio.yaml), so a failing
# migration stops the release instead of a serving replica.
ENV SKIP_INIT=true
ENV GLITCHTIP_ENABLE_UPTIME=false
# Nine's single databases allow 20 connections. Each replica opens up to
# DATABASE_POOL_MAX_SIZE: 2 replicas plus 1 during a rollout use at most 15,
# leaving room for the deploy job and `nctl exec`.
ENV DATABASE_POOL_MAX_SIZE=5
ENV DATABASE_POOL_MIN_SIZE=1
# Nine's database certificates are issued for "PostgreSQL", not the hostname,
# so verify-full fails the handshake. verify-ca still checks the CA.
ENV DATABASE_SSLMODE=verify-ca

# Adds GLITCHTIP_SSO_ONLY on top of GlitchTip's settings.
ENV DJANGO_SETTINGS_MODULE=deploio.settings
COPY deploio/ /code/deploio/
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["./bin/start.sh"]
