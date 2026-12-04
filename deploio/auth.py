from allauth_async.account.auth_backends import AsyncAuthenticationBackend


class SSOOnlyBackend(AsyncAuthenticationBackend):
    """Rejects every password, but still logs in social accounts and restores sessions.

    allauth logs a social account in through the first AuthenticationBackend
    subclass in AUTHENTICATION_BACKENDS without calling authenticate().
    """

    def authenticate(self, request, *args, **kwargs):
        return None

    async def aauthenticate(self, request, *args, **kwargs):
        return None
