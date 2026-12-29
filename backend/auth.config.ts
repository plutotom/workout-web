import type { AuthConfig } from "convex/server";

import { clerkIssuer, pilotAccounts } from "./lib/auth_issuers";

const clientId = process.env.WORKOS_CLIENT_ID;

const authConfig: AuthConfig = {
  providers: [
    {
      type: "customJwt" as const,
      issuer: `https://api.workos.com/`,
      algorithm: "RS256" as const,
      jwks: `https://api.workos.com/sso/jwks/${clientId}`,
      applicationID: clientId,
    },
    {
      type: "customJwt" as const,
      issuer: `https://api.workos.com/user_management/${clientId}`,
      algorithm: "RS256" as const,
      jwks: `https://api.workos.com/sso/jwks/${clientId}`,
    },
  ],
};

const nativeIssuer = clerkIssuer();
if (nativeIssuer && pilotAccounts()) {
  authConfig.providers.push({ domain: nativeIssuer, applicationID: "convex" });
}

export default authConfig;
