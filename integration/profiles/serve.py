"""API server for the integration stack, port 8000.

REQUIRE_CLIENT_CERT=0 drops the mTLS requirement, for the auth profile where
callers authenticate with a bearer token (JWT) through oauth2-proxy.
"""
import os
from certified import Certified
from lclstream_api.server import app

require = os.environ.get("REQUIRE_CLIENT_CERT", "1") == "1"
Certified().serve(app, "https://0.0.0.0:8000", require_client_cert=require)
