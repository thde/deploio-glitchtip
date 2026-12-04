"""GlitchTip's settings plus this image's additions."""

from glitchtip.settings import *  # noqa: F403
from glitchtip.settings import env

# Users can set a password in their account settings, which would bypass the
# identity provider and its MFA. Without a password backend, none is ever checked.
if env.bool("GLITCHTIP_SSO_ONLY", False):
    AUTHENTICATION_BACKENDS = ("deploio.auth.SSOOnlyBackend",)
