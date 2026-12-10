# TI-002: writes without a token, or with a wrong one, are refused.
POST {{base_url}}/write
```
conformance_auth,site=conformance,node=hurl,source=auth value=1
```
HTTP 401

POST {{base_url}}/write
Authorization: Bearer not-the-token
```
conformance_auth,site=conformance,node=hurl,source=auth value=1
```
HTTP 401

# ...and accepted with the right one.
POST {{base_url}}/write
Authorization: Bearer {{token}}
```
conformance_auth,site=conformance,node=hurl,source=auth value=1
```
HTTP 204
