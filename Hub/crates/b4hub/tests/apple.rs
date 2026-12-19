//! Sign in with Apple against a fake Apple on a loopback port: the native flow
//! (`/v1/auth/apple/begin`, `/v1/auth/apple/native`), the web flow (`/v1/auth/apple/start`,
//! Apple's form post to `/v1/auth/apple/callback`, `/v1/auth/handoff`), linking
//! (`/v1/me/apple`, `/v1/me/apple/native`), and revoking at Apple when an account is deleted.
//! Run with `source <(../scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per
//! test.
//!
//! The fake serves `/auth/keys` (an EC P-256 key generated here, and a fixed RSA test key, since
//! the real Apple signs with RS256), `/auth/token` (checks the client secret, answers a signed
//! `id_token` and a fresh refresh token for a code it was told about), and `/auth/revoke`
//! (checks the client secret and records the call).

mod common;

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use axum::body::Bytes;
use axum::extract::State;
use axum::http::StatusCode;
use axum::response::IntoResponse;
use axum::routing::{get, post};
use axum::{Json, Router};
use b4hub::apple::{open_refresh_token, sha256_hex};
use b4hub::cli::Settings;
use b4hub::config::{AppleCallback, AppleConfig, Config, Signup};
use b4hub_db::accounts::{self, Identity, Principal};
use b4hub_db::{ceremonies, devices, Db};
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine;
use common::authenticator::Authenticator;
use common::{Answer, Hub, ORIGIN};
use jsonwebtoken::{Algorithm, DecodingKey, EncodingKey, Header, Validation};
use p256::ecdsa::signature::Signer;
use p256::ecdsa::{Signature, SigningKey};
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;
use tokio::net::TcpListener;
use tokio::task::JoinHandle;
use url::Url;

const TEAM_ID: &str = "TEAM123456";
const KEY_ID: &str = "KEYID12345";
const BUNDLE_ID: &str = "com.cacheplane.b4app.ios";
const SERVICES_ID: &str = "com.cacheplane.b4app.signin";
const PUBLIC_URL: &str = "https://hub.local.test";
const CALLBACK_URL: &str = "https://hub.local.test/v1/auth/apple/callback";

const BEGIN: &str = "/v1/auth/apple/begin";
const NATIVE: &str = "/v1/auth/apple/native";
const CALLBACK: &str = "/v1/auth/apple/callback";
const HANDOFF: &str = "/v1/auth/handoff";
const LINK: &str = "/v1/me/apple";
const LINK_NATIVE: &str = "/v1/me/apple/native";
const LINK_HANDOFF: &str = "/v1/me/apple/handoff";
const STEP_UP: &str = "/v1/me/step-up/apple";
const STEP_UP_NATIVE: &str = "/v1/me/step-up/apple/native";
const STEP_UP_HANDOFF: &str = "/v1/me/step-up/apple/handoff";

/// The EC key's id in the fake's key set, and the RSA key's.
const EC_KID: &str = "ec-1";
const RSA_KID: &str = "rsa-1";

/// A 2048-bit RSA key generated for these tests only, and its modulus in base64url.
const RSA_PEM: &str = "-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCx3UPGQfY+8tMV
s+/GNwaNpBOakOAoC0EKEbmYUWnkbU6JatmviLoA9WW1Pvd5wDJObJPN8H92qNs6
SXNqLa6kXccnj0cH1ozDrEwMcOEc/zDZWhamxvUshWAaR41vvgVyIchn7C5iB1jw
A5/H7sk9EeLoRYbk1vQLiIA19AHbxpRdaelMPEGyVST/89kGqAN4pcMtfkq6UF0k
tMz6pR16bTKib+2l4WDzwtoR8T9LwLkGwHB0dsffsbS5Utn5kprHwh+wDLdZPemx
ixL0lCSVoUs3T5v8Au7uMzxh+E/s68EpXIlkFqixmxUd8IM6TcONfNOrkL2RKgGV
ClEIm+sXAgMBAAECggEAA9EyV6ppvP8cHZ6fejsLFnYbf5k1XlajfjJUL9srcR4R
beyPoG9IQqYBmUqxJ/lCeyFkaKqNKcBE+DLEWdaCJX/nuscd6KKnoblsZmXzxtoJ
M9j1nH2vnFV+cwHvHKNQ3ZqxAN32Pt9WfswtHS7YPcnI+2AmnXmpgifbTI0gjxVi
Qzb3Y02iUvVrv0czNTpnUc32YpFn+b93aJA+JqWmMQn9Cqh+a0GXyvSDikF6JkLt
Ek2rxQrTiOqE/gWRxXIQonYWKHrG4x1YtxHhip3VGTHDWeTJAPcopzeG/QwcEvph
GADuWJJQW2tTAqmZRkdn9SjnGzZC3/gHe30rtSA3WQKBgQDjfFqmY/c+YTQgfX5d
jiONlAiJlPdE+YEw2WdpF6mHqvKW3SScRUYfgVHP9jcYy/DUj67sv9dyL/vKNRsm
eFarSHxBq8sVqxFAU1CzJt4xptuG7EordWcj2Y0li7ZXQjgUqzGe2+smRxHpKaIt
KZ7qR90yRw9k8MGaj6baBOGZXwKBgQDIKKPDuQiP0DhHFv2J9Cyhib0iM6PFv3Rp
WpBU5AUrknjdW/5nWvZAtdI8HNDrTUo8JzZEgjAFMWJjo1SWeJ5MaNhdgQmYmXk6
ibYfR90iKPNaPhLWCv4mM0jz4IYFkt3jNXMFMjss60bABghF42uNXGaFbtAkQZjT
loPrFZQxSQKBgGpdc7lHFozJQGlMpDA0TLVfGRrTV0ad7uUbUfnWgYMY0DLwFbUn
wuDqQ4mcUyi5+tI4mI7EKIWQoAdtC1PSgpu12buPCvcHtJpCGoKZ0tyeaxjMFOX7
EA24JAIBMHHeWYB4h0wDAhE0u9AsklLRmidrEKb4iN8mny+YqWhZTe67AoGARAo8
kR3nISwA1XmlOi38tfTijCvNsj0Az4dvpMvWThd+apEJDA1JxHmKO9D32+TsJUKX
Gfa/aCR/c6tj57qc5RCG7FIe9vbE1PdXJ48ARspw3u5W7NfTyRyJ4g0iweZI8yGK
Nev7Xauk40Wprkg+mVEdsKIYsxpxXwu9UD6Hn7ECgYBS2A0QUtqD1ZQ6rfS6oTzS
8ttEtz4KQoxXD5W2XrIr4mYFO3axbiLks17gGgElK5neeDUYj5srGecW5HmWppX2
nG56VkpLGb8+vke/PAC+nOUrzmciTDcDMh6oZgb4uB18QxSPPCFm5uiVilsDIetW
lWzs/4gB6mcRXKZjJFyqwg==
-----END PRIVATE KEY-----";
const RSA_N: &str = "sd1DxkH2PvLTFbPvxjcGjaQTmpDgKAtBChG5mFFp5G1OiWrZr4i6APVltT73ecAyTmyTzfB_dqjbOklzai2upF3HJ49HB9aMw6xMDHDhHP8w2VoWpsb1LIVgGkeNb74FciHIZ-wuYgdY8AOfx-7JPRHi6EWG5Nb0C4iANfQB28aUXWnpTDxBslUk__PZBqgDeKXDLX5KulBdJLTM-qUdem0yom_tpeFg88LaEfE_S8C5BsBwdHbH37G0uVLZ-ZKax8IfsAy3WT3psYsS9JQklaFLN0-b_ALu7jM8YfhP7OvBKVyJZBaosZsVHfCDOk3DjXzTq5C9kSoBlQpRCJvrFw";

/// That RSA key's public half, as PEM: what an algorithm-confusion attack uses as an HMAC secret.
const RSA_PUBLIC_PEM: &str = "-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAsd1DxkH2PvLTFbPvxjcG
jaQTmpDgKAtBChG5mFFp5G1OiWrZr4i6APVltT73ecAyTmyTzfB/dqjbOklzai2u
pF3HJ49HB9aMw6xMDHDhHP8w2VoWpsb1LIVgGkeNb74FciHIZ+wuYgdY8AOfx+7J
PRHi6EWG5Nb0C4iANfQB28aUXWnpTDxBslUk//PZBqgDeKXDLX5KulBdJLTM+qUd
em0yom/tpeFg88LaEfE/S8C5BsBwdHbH37G0uVLZ+ZKax8IfsAy3WT3psYsS9JQk
laFLN0+b/ALu7jM8YfhP7OvBKVyJZBaosZsVHfCDOk3DjXzTq5C9kSoBlQpRCJvr
FwIDAQAB
-----END PUBLIC KEY-----
";

/// The DER of a PKCS #8 `PrivateKeyInfo` for a P-256 key, up to the 32-byte scalar (no
/// optional public key), as an Apple `.p8` file holds it.
const PKCS8_P256_PREFIX: [u8; 35] = [
    0x30, 0x41, 0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
    0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x04, 0x27, 0x30, 0x25, 0x02, 0x01,
    0x01, 0x04, 0x20,
];

fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("randomness");
    bytes
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs()
}

fn b64(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

/// A fresh P-256 key and its scalar.
fn ec_key() -> (SigningKey, [u8; 32]) {
    let scalar = random::<32>();
    (
        SigningKey::from_bytes(&scalar.into()).expect("a valid scalar"),
        scalar,
    )
}

fn ec_jwk(kid: &str, key: &SigningKey) -> Value {
    let point = key.verifying_key().to_sec1_point(false);
    json!({
        "kty": "EC", "crv": "P-256", "alg": "ES256", "use": "sig", "kid": kid,
        "x": b64(point.x().unwrap()), "y": b64(point.y().unwrap()),
    })
}

/// Signs `claims` as an ES256 JWS by hand (independently of the hub's JWT library).
fn sign_es256(kid: &str, key: &SigningKey, claims: &Value) -> String {
    let header = json!({"alg": "ES256", "kid": kid, "typ": "JWT"});
    let input = format!(
        "{}.{}",
        b64(header.to_string().as_bytes()),
        b64(claims.to_string().as_bytes())
    );
    let signature: Signature = key.sign(input.as_bytes());
    format!("{input}.{}", b64(&signature.to_bytes()))
}

fn sign_rs256(kid: &str, claims: &Value) -> String {
    let mut header = Header::new(Algorithm::RS256);
    header.kid = Some(kid.into());
    jsonwebtoken::encode(
        &header,
        claims,
        &EncodingKey::from_rsa_pem(RSA_PEM.as_bytes()).unwrap(),
    )
    .unwrap()
}

// ---- The fake Apple ----

/// A code the fake will exchange once: for whom, and which client and redirect it was issued to.
#[derive(Clone)]
struct Grant {
    sub: String,
    client_id: String,
    redirect_uri: Option<String>,
}

#[derive(Default)]
struct Calls {
    jwks_fetches: usize,
    /// `(client_id, redirect_uri)` of each successful exchange.
    exchanges: Vec<(String, Option<String>)>,
    /// `(client_id, token)` of each revoke.
    revoked: Vec<(String, String)>,
    /// Every refresh token issued and every client secret seen, for the log test.
    refresh_tokens: Vec<String>,
    client_secrets: Vec<String>,
    /// Client secrets that did not verify.
    bad_secrets: usize,
}

struct FakeState {
    issuer: String,
    keys: Vec<Value>,
    signing: SigningKey,
    team_key: DecodingKey,
    codes: HashMap<String, Grant>,
    calls: Calls,
    fail_revoke: bool,
    /// The key that signs the `id_token` in a code exchange's answer (RS256, as Apple's, unless a
    /// test asks for the EC key), and whether the answer leaves it out.
    exchange_kid: &'static str,
    omit_id_token: bool,
}

type Shared = Arc<Mutex<FakeState>>;

struct FakeApple {
    base: String,
    state: Shared,
    /// The team's `.p8` key, for the hub's configuration.
    team_pem: String,
    server: JoinHandle<()>,
}

impl Drop for FakeApple {
    fn drop(&mut self) {
        self.server.abort();
    }
}

impl FakeApple {
    async fn start() -> FakeApple {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (signing, _) = ec_key();
        let (team, team_scalar) = ec_key();
        let point = team.verifying_key().to_sec1_point(false);
        let team_key =
            DecodingKey::from_ec_components(&b64(point.x().unwrap()), &b64(point.y().unwrap()))
                .unwrap();
        let mut der = PKCS8_P256_PREFIX.to_vec();
        der.extend_from_slice(&team_scalar);
        let team_pem = format!(
            "-----BEGIN PRIVATE KEY-----\n{}\n-----END PRIVATE KEY-----",
            STANDARD.encode(der)
        );
        let keys = vec![
            ec_jwk(EC_KID, &signing),
            json!({"kty": "RSA", "kid": RSA_KID, "use": "sig", "alg": "RS256",
                   "n": RSA_N, "e": "AQAB"}),
        ];
        let state = Arc::new(Mutex::new(FakeState {
            issuer: base.clone(),
            keys,
            signing,
            team_key,
            codes: HashMap::new(),
            calls: Calls::default(),
            fail_revoke: false,
            exchange_kid: RSA_KID,
            omit_id_token: false,
        }));
        let app = Router::new()
            .route("/auth/keys", get(keys_route))
            .route("/auth/token", post(token_route))
            .route("/auth/revoke", post(revoke_route))
            .with_state(state.clone());
        let server = tokio::spawn(async move {
            axum::serve(listener, app).await.unwrap();
        });
        FakeApple {
            base,
            state,
            team_pem,
            server,
        }
    }

    fn calls<T>(&self, read: impl FnOnce(&Calls) -> T) -> T {
        read(&self.state.lock().unwrap().calls)
    }

    /// An identity token as Apple would issue it, signed with the RSA key (RS256, as Apple does).
    fn token(&self, sub: &str, aud: &str, nonce: Option<&str>) -> String {
        self.token_with(RSA_KID, &self.claims(sub, aud, nonce))
    }

    fn claims(&self, sub: &str, aud: &str, nonce: Option<&str>) -> Value {
        let issuer = self.state.lock().unwrap().issuer.clone();
        let mut claims = json!({
            "iss": issuer, "aud": aud, "sub": sub, "iat": now(), "exp": now() + 600,
            "email": format!("{sub}@privaterelay.appleid.com"), "email_verified": true,
            "is_private_email": true,
        });
        if let Some(nonce) = nonce {
            claims["nonce"] = json!(nonce);
        }
        claims
    }

    /// `claims` signed with the key `kid` names (the EC or the RSA key).
    fn token_with(&self, kid: &str, claims: &Value) -> String {
        if kid == RSA_KID {
            sign_rs256(kid, claims)
        } else {
            let state = self.state.lock().unwrap();
            sign_es256(kid, &state.signing, claims)
        }
    }

    /// A code the fake will exchange once for `sub`, issued to `client_id`.
    fn code(&self, sub: &str, client_id: &str, redirect_uri: Option<&str>) -> String {
        let code = format!("c.{}", b64(&random::<16>()));
        self.state.lock().unwrap().codes.insert(
            code.clone(),
            Grant {
                sub: sub.into(),
                client_id: client_id.into(),
                redirect_uri: redirect_uri.map(str::to_string),
            },
        );
        code
    }
}

fn form(body: &Bytes) -> HashMap<String, String> {
    url::form_urlencoded::parse(body).into_owned().collect()
}

/// Whether `secret` is a client secret the team key signed for `client_id`, as Apple checks it.
fn secret_ok(state: &FakeState, secret: &str, client_id: &str) -> bool {
    let Ok(header) = jsonwebtoken::decode_header(secret) else {
        return false;
    };
    let mut validation = Validation::new(Algorithm::ES256);
    validation.set_issuer(&[TEAM_ID]);
    validation.set_audience(&["https://appleid.apple.com"]);
    validation.sub = Some(client_id.into());
    validation.set_required_spec_claims(&["exp", "iss", "aud", "sub"]);
    let Ok(data) = jsonwebtoken::decode::<Value>(secret, &state.team_key, &validation) else {
        return false;
    };
    let lifetime =
        data.claims["exp"].as_u64().unwrap_or(0) - data.claims["iat"].as_u64().unwrap_or(0);
    header.kid.as_deref() == Some(KEY_ID) && lifetime == 300
}

async fn keys_route(State(state): State<Shared>) -> Json<Value> {
    let mut state = state.lock().unwrap();
    state.calls.jwks_fetches += 1;
    Json(json!({"keys": state.keys}))
}

async fn token_route(State(state): State<Shared>, body: Bytes) -> axum::response::Response {
    let fields = form(&body);
    let field = |name: &str| fields.get(name).cloned().unwrap_or_default();
    let mut state = state.lock().unwrap();
    let client_id = field("client_id");
    state.calls.client_secrets.push(field("client_secret"));
    if !secret_ok(&state, &field("client_secret"), &client_id) {
        state.calls.bad_secrets += 1;
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error": "invalid_client"})),
        )
            .into_response();
    }
    let redirect_uri = fields.get("redirect_uri").cloned();
    let grant = match state.codes.remove(&field("code")) {
        Some(grant)
            if field("grant_type") == "authorization_code"
                && grant.client_id == client_id
                && grant.redirect_uri == redirect_uri =>
        {
            grant
        }
        _ => {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error": "invalid_grant"})),
            )
                .into_response()
        }
    };
    let refresh = format!("r.{}", b64(&random::<24>()));
    state.calls.refresh_tokens.push(refresh.clone());
    state
        .calls
        .exchanges
        .push((client_id.clone(), redirect_uri));
    let claims = json!({
        "iss": state.issuer, "aud": client_id, "sub": grant.sub, "iat": now(),
        "exp": now() + 600,
    });
    let id_token = if state.exchange_kid == RSA_KID {
        sign_rs256(RSA_KID, &claims)
    } else {
        sign_es256(state.exchange_kid, &state.signing, &claims)
    };
    let mut answer = json!({
        "access_token": "a.unused", "token_type": "Bearer", "expires_in": 3600,
        "refresh_token": refresh, "id_token": id_token,
    });
    if state.omit_id_token {
        answer.as_object_mut().unwrap().remove("id_token");
    }
    Json(answer).into_response()
}

async fn revoke_route(State(state): State<Shared>, body: Bytes) -> StatusCode {
    let fields = form(&body);
    let field = |name: &str| fields.get(name).cloned().unwrap_or_default();
    let mut state = state.lock().unwrap();
    state.calls.client_secrets.push(field("client_secret"));
    if !secret_ok(&state, &field("client_secret"), &field("client_id"))
        || field("token_type_hint") != "refresh_token"
    {
        state.calls.bad_secrets += 1;
        return StatusCode::BAD_REQUEST;
    }
    state
        .calls
        .revoked
        .push((field("client_id"), field("token")));
    if state.fail_revoke {
        StatusCode::SERVICE_UNAVAILABLE
    } else {
        StatusCode::OK
    }
}

// ---- The hub ----

fn apple_config(fake: &FakeApple, signup: Signup) -> Config {
    let mut config = common::config(signup);
    config.public_url = Some(Url::parse(PUBLIC_URL).unwrap());
    config.apple = Some(AppleConfig {
        team_id: TEAM_ID.into(),
        key_id: KEY_ID.into(),
        private_key_pem: fake.team_pem.clone(),
        audiences: vec![BUNDLE_ID.into(), SERVICES_ID.into()],
        services_id: Some(SERVICES_ID.into()),
        callback: Some(AppleCallback::Scheme("b4app".into())),
        base_url: Url::parse(&fake.base).unwrap(),
    });
    config
}

struct Setup {
    admin: Db,
    hub: Hub,
    fake: FakeApple,
}

async fn setup(pool: &PgPool, signup: Signup) -> Setup {
    let fake = FakeApple::start().await;
    let (admin, app) = common::migrated(pool).await;
    let hub = Hub::start(app, apple_config(&fake, signup)).await;
    Setup { admin, hub, fake }
}

fn device(name: &str, platform: &str) -> Value {
    json!({"deviceName": name, "platform": platform})
}

fn bearer(token: &str) -> String {
    format!("Bearer {token}")
}

async fn authed(hub: &Hub, method: &str, path: &str, body: Option<&Value>, token: &str) -> Answer {
    let auth = bearer(token);
    hub.send(method, path, body, &[("authorization", auth.as_str())])
        .await
}

/// A step-up grant for the device of `token`, written straight to the store: these tests are about
/// Apple, and `accounts.rs` covers how a passkey earns one (an Apple step-up is tested below).
async fn grant(hub: &Hub, token: &str) -> String {
    let device = devices::authenticate(&hub.state.db, token)
        .await
        .unwrap()
        .expect("the token authenticates");
    ceremonies::create_step_up(
        &hub.state.db,
        Principal::from(device),
        device.device_id,
        "passkey",
    )
    .await
    .unwrap()
    .token
}

/// `authed`, with a fresh step-up grant for a change that needs one.
async fn stepped(hub: &Hub, method: &str, path: &str, body: Option<&Value>, token: &str) -> Answer {
    let grant = grant(hub, token).await;
    hub.stepped(method, path, body, token, Some(&grant)).await
}

fn token_of(session: &Value) -> &str {
    session["token"].as_str().expect("a session has a token")
}

/// Begins a native ceremony; answers `(ceremonyId, nonce)`.
async fn begin_native(hub: &Hub) -> (Value, String) {
    let begun = hub.post(BEGIN, Some(&json!({}))).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    (
        begun.body["ceremonyId"].clone(),
        begun.body["nonce"].as_str().unwrap().to_string(),
    )
}

/// The native flow end to end for `sub` on an iPhone, with the identity token signed by `kid`.
async fn native(setup: &Setup, sub: &str, kid: &str, full_name: Option<&str>) -> Answer {
    native_on(setup, sub, kid, full_name, device("Brian's iPhone", "ios")).await
}

/// `native` with the request's `device` given.
async fn native_on(
    setup: &Setup,
    sub: &str,
    kid: &str,
    full_name: Option<&str>,
    device: Value,
) -> Answer {
    let (ceremony, nonce) = begin_native(&setup.hub).await;
    let token = setup.fake.token_with(
        kid,
        &setup.fake.claims(sub, BUNDLE_ID, Some(&sha256_hex(&nonce))),
    );
    let code = setup.fake.code(sub, BUNDLE_ID, None);
    let mut body = json!({
        "ceremonyId": ceremony, "identityToken": token, "authorizationCode": code,
        "device": device,
    });
    if let Some(name) = full_name {
        body["fullName"] = json!(name);
    }
    setup.hub.post(NATIVE, Some(&body)).await
}

/// A random verifier and the `verifierHash` that goes with it.
fn new_verifier() -> (String, String) {
    let verifier = b64(&random::<32>());
    let hash = sha256_hex(&verifier);
    (verifier, hash)
}

/// The query of `location` as pairs.
fn query(location: &str) -> HashMap<String, String> {
    Url::parse(location)
        .unwrap()
        .query_pairs()
        .into_owned()
        .collect()
}

fn location(answer: &Answer) -> String {
    assert_eq!(answer.status, StatusCode::FOUND, "{}", answer.body);
    answer.headers["location"].to_str().unwrap().to_string()
}

/// A web ceremony begun at `begin_path` (with `token` when it is the link route), started:
/// answers the ceremony id and the nonce claim the authorize URL carried.
async fn begin_web(
    hub: &Hub,
    begin_path: &str,
    token: Option<&str>,
    verifier_hash: &str,
    scheme: &str,
) -> (String, String) {
    let body = json!({"verifierHash": verifier_hash, "scheme": scheme});
    let begun = match token {
        Some(token) => stepped(hub, "POST", begin_path, Some(&body), token).await,
        None => hub.post(begin_path, Some(&body)).await,
    };
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    // The answer names where the result comes back, which the app waits for.
    assert_eq!(begun.body["callback"], format!("{scheme}://auth"));
    let ceremony = begun.body["ceremonyId"].as_str().unwrap().to_string();
    let started = hub
        .get(&format!("/v1/auth/apple/start?ceremony={ceremony}"), None)
        .await;
    let params = query(&location(&started));
    assert_eq!(params["state"], ceremony);
    let nonce_claim = params["nonce"].clone();
    assert_eq!(
        nonce_claim,
        sha256_hex(begun.body["nonce"].as_str().unwrap())
    );
    (ceremony, nonce_claim)
}

/// Apple's form post for a web ceremony, for `sub`; answers the hub's redirect.
async fn apple_posts(
    setup: &Setup,
    ceremony: &str,
    nonce_claim: &str,
    sub: &str,
    user: Option<&str>,
) -> Answer {
    let token = setup.fake.token(sub, SERVICES_ID, Some(nonce_claim));
    let code = setup.fake.code(sub, SERVICES_ID, Some(CALLBACK_URL));
    let mut fields = vec![
        ("state", ceremony),
        ("code", code.as_str()),
        ("id_token", token.as_str()),
    ];
    if let Some(user) = user {
        fields.push(("user", user));
    }
    setup.hub.post_form(CALLBACK, &fields).await
}

/// The handoff code a callback's redirect to `scheme` carries.
fn handoff_in(location: &str, scheme: &str) -> String {
    let prefix = format!("{scheme}://auth?handoff=");
    location
        .strip_prefix(&prefix)
        .unwrap_or_else(|| panic!("{location} is not a {scheme} handoff"))
        .to_string()
}

async fn redeem(hub: &Hub, handoff: &str, verifier: &str) -> Answer {
    redeem_on(
        hub,
        handoff,
        verifier,
        device("Brian's MacBook Pro", "macos"),
    )
    .await
}

/// `redeem` with the request's `device` given.
async fn redeem_on(hub: &Hub, handoff: &str, verifier: &str, device: Value) -> Answer {
    hub.post(
        HANDOFF,
        Some(&json!({"handoff": handoff, "verifier": verifier, "device": device})),
    )
    .await
}

/// `device(name, platform)` offering `candidates` to reuse.
fn device_with_candidates(name: &str, platform: &str, candidates: Vec<String>) -> Value {
    let mut device = device(name, platform);
    device["candidateDeviceIds"] = json!(candidates);
    device
}

fn many_candidates(count: u128) -> Vec<String> {
    (0..count)
        .map(|n| Uuid::from_u128(n + 1).to_string())
        .collect()
}

async fn count(pool: &PgPool, sql: &str) -> i64 {
    sqlx::query_scalar(sql).fetch_one(pool).await.unwrap()
}

// ---- The native flow ----

#[sqlx::test(migrations = false)]
async fn native_sign_up_then_sign_in_same_sub(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;

    let up = native(&setup, "001.alice", EC_KID, Some("  Alice Appleseed ")).await;
    assert_eq!(up.status, StatusCode::OK, "{}", up.body);
    assert_eq!(up.body["needsOnboarding"], true);
    assert_eq!(up.body["user"]["displayName"], "Alice Appleseed");
    assert_eq!(up.body["org"]["name"], "My Org");
    // The code was exchanged as the iOS app's (no redirect URI in the native flow).
    assert_eq!(
        setup.fake.calls(|c| c.exchanges.clone()),
        [(BUNDLE_ID.to_string(), None)]
    );
    assert_eq!(setup.fake.calls(|c| c.bad_secrets), 0);

    // Apple's own algorithm (RS256) signs the next one, and the exchange's answer is signed
    // ES256 this time; the name is not sent again.
    setup.fake.state.lock().unwrap().exchange_kid = EC_KID;
    let again = native(&setup, "001.alice", RSA_KID, None).await;
    assert_eq!(again.status, StatusCode::OK, "{}", again.body);
    assert_eq!(again.body["org"], up.body["org"]);
    assert_eq!(again.body["user"], up.body["user"]);
    assert_ne!(again.body["deviceId"], up.body["deviceId"]);
    // Still onboarding: Apple's name is only the prefill.
    assert_eq!(again.body["needsOnboarding"], true);

    let me = setup.hub.get("/v1/me", Some(token_of(&again.body))).await;
    assert_eq!(me.status, StatusCode::OK, "{}", me.body);
    assert_eq!(me.body["onboarded"], false);
    assert_eq!(me.body["user"]["fullName"], Value::Null);
    let identities = me.body["identities"].as_array().unwrap();
    assert_eq!(identities.len(), 1);
    assert_eq!(identities[0]["kind"], "apple");
    assert_eq!(identities[0]["name"], "001.alice@privaterelay.appleid.com");
    assert!(identities[0]["lastUsedAt"].is_string());
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 1);
}

#[sqlx::test(migrations = false)]
async fn native_reuses_a_candidate_device_and_caps_them(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let up = native(&setup, "001.cand", EC_KID, None).await;
    assert_eq!(up.status, StatusCode::OK, "{}", up.body);
    let phone = up.body["deviceId"].as_str().unwrap().to_string();

    let unknown = Uuid::from_u128(77).to_string();
    let again = native_on(
        &setup,
        "001.cand",
        EC_KID,
        None,
        device_with_candidates("Brian's iPhone", "ios", vec![unknown, phone.clone()]),
    )
    .await;
    assert_eq!(again.status, StatusCode::OK, "{}", again.body);
    assert_eq!(again.body["deviceId"], phone.as_str());

    let over = native_on(
        &setup,
        "001.cand",
        EC_KID,
        None,
        device_with_candidates("Brian's iPhone", "ios", many_candidates(33)),
    )
    .await;
    assert_eq!(over.status, StatusCode::BAD_REQUEST, "{}", over.body);
    assert_eq!(over.code(), "invalid_request");
}

#[sqlx::test(migrations = false)]
async fn handoff_reuses_a_candidate_device_and_caps_them(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let (handoff, verifier) = web_handoff(&setup, "001.webcand").await;
    let first = redeem(&setup.hub, &handoff, &verifier).await;
    assert_eq!(first.status, StatusCode::OK, "{}", first.body);
    let mac = first.body["deviceId"].as_str().unwrap().to_string();

    // Too many candidates is refused before the handoff is used up, so it still redeems.
    let (handoff, verifier) = web_handoff(&setup, "001.webcand").await;
    let over = redeem_on(
        &setup.hub,
        &handoff,
        &verifier,
        device_with_candidates("Mac", "macos", many_candidates(33)),
    )
    .await;
    assert_eq!(over.status, StatusCode::BAD_REQUEST, "{}", over.body);
    assert_eq!(over.code(), "invalid_request");

    let again = redeem_on(
        &setup.hub,
        &handoff,
        &verifier,
        device_with_candidates(
            "Mac",
            "macos",
            vec![Uuid::from_u128(78).to_string(), mac.clone()],
        ),
    )
    .await;
    assert_eq!(again.status, StatusCode::OK, "{}", again.body);
    assert_eq!(again.body["deviceId"], mac.as_str());
}

#[sqlx::test(migrations = false)]
async fn native_validates_before_using_the_ceremony(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let (ceremony, nonce) = begin_native(&setup.hub).await;
    let token = setup
        .fake
        .token("001.v", BUNDLE_ID, Some(&sha256_hex(&nonce)));
    let code = setup.fake.code("001.v", BUNDLE_ID, None);
    let good = json!({
        "ceremonyId": ceremony, "identityToken": token, "authorizationCode": code,
        "device": device("iPhone", "ios"),
    });
    let mut long_name = good.clone();
    long_name["fullName"] = json!("x".repeat(201));
    let mut extra = good.clone();
    extra["email"] = json!("a@b.c");
    let mut bad_device = good.clone();
    bad_device["device"]["platform"] = json!("android");
    for body in [long_name, extra, bad_device] {
        let answer = setup.hub.post(NATIVE, Some(&body)).await;
        assert_eq!(answer.code(), "invalid_request", "{}", answer.body);
    }
    // None of those used the ceremony.
    let answer = setup.hub.post(NATIVE, Some(&good)).await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    // It is single use.
    let replay = setup.hub.post(NATIVE, Some(&good)).await;
    assert_eq!(replay.code(), "ceremony_expired");
}

#[sqlx::test(migrations = false)]
async fn native_new_sub_when_signup_closed_is_signup_closed(pool: PgPool) {
    let setup = setup(&pool, Signup::Closed).await;
    let answer = native(&setup, "001.new", EC_KID, Some("New Person")).await;
    assert_eq!(answer.status, StatusCode::FORBIDDEN, "{}", answer.body);
    assert_eq!(answer.code(), "signup_closed");
    // Refused before the code was exchanged, so Apple holds no grant for it.
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);
}

/// Sends `token` through the native flow for a fresh ceremony whose nonce `nonce_for` turns
/// into the token's claims; asserts it is rejected and nothing was exchanged or created.
async fn assert_native_rejected(setup: &Setup, pool: &PgPool, token: impl Fn(&str) -> String) {
    let (ceremony, nonce) = begin_native(&setup.hub).await;
    let answer = setup
        .hub
        .post(
            NATIVE,
            Some(&json!({
                "ceremonyId": ceremony, "identityToken": token(&nonce),
                "authorizationCode": setup.fake.code("001.x", BUNDLE_ID, None),
                "device": device("iPhone", "ios"),
            })),
        )
        .await;
    assert_eq!(answer.status, StatusCode::UNAUTHORIZED, "{}", answer.body);
    assert_eq!(answer.code(), "credential_rejected");
    assert_eq!(
        answer.body["error"]["message"],
        "the credential could not be verified"
    );
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
    assert_eq!(count(pool, "SELECT count(*) FROM users").await, 0);
}

#[sqlx::test(migrations = false)]
async fn wrong_aud_rejected(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let fake = &setup.fake;
    assert_native_rejected(&setup, &pool, |nonce| {
        fake.token("001.x", "com.example.other", Some(&sha256_hex(nonce)))
    })
    .await;
    // The wrong issuer, too.
    assert_native_rejected(&setup, &pool, |nonce| {
        let mut claims = fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce)));
        claims["iss"] = json!("https://appleid.apple.com.evil");
        fake.token_with(EC_KID, &claims)
    })
    .await;
}

#[sqlx::test(migrations = false)]
async fn wrong_nonce_rejected(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let fake = &setup.fake;
    // Another ceremony's nonce, the raw nonce instead of its hash, and none at all.
    assert_native_rejected(&setup, &pool, |_| {
        fake.token("001.x", BUNDLE_ID, Some(&sha256_hex("another ceremony")))
    })
    .await;
    assert_native_rejected(&setup, &pool, |nonce| {
        fake.token("001.x", BUNDLE_ID, Some(nonce))
    })
    .await;
    assert_native_rejected(&setup, &pool, |_| fake.token("001.x", BUNDLE_ID, None)).await;
}

#[sqlx::test(migrations = false)]
async fn expired_token_rejected(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let fake = &setup.fake;
    assert_native_rejected(&setup, &pool, |nonce| {
        let mut claims = fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce)));
        claims["iat"] = json!(now() - 7200);
        claims["exp"] = json!(now() - 3600);
        fake.token_with(EC_KID, &claims)
    })
    .await;
}

#[sqlx::test(migrations = false)]
async fn forged_tokens_rejected(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let fake = &setup.fake;
    // Signed by a key Apple never published, under a kid it did.
    assert_native_rejected(&setup, &pool, |nonce| {
        let (stranger, _) = ec_key();
        sign_es256(
            EC_KID,
            &stranger,
            &fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce))),
        )
    })
    .await;
    // An RS256 header on the EC key's kid.
    assert_native_rejected(&setup, &pool, |nonce| {
        sign_rs256(
            EC_KID,
            &fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce))),
        )
    })
    .await;
    // Not a JWT at all, and a JWT naming no key.
    assert_native_rejected(&setup, &pool, |_| "not.a.jwt".into()).await;
    assert_native_rejected(&setup, &pool, |nonce| {
        let claims = fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce)));
        let header = json!({"alg": "ES256"});
        format!(
            "{}.{}.{}",
            b64(header.to_string().as_bytes()),
            b64(claims.to_string().as_bytes()),
            b64(&[0; 64])
        )
    })
    .await;
}

#[sqlx::test(migrations = false)]
async fn algorithm_confusion_rejected(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let fake = &setup.fake;
    let unsigned = |header: Value, claims: &Value, signature: &[u8]| {
        format!(
            "{}.{}.{}",
            b64(header.to_string().as_bytes()),
            b64(claims.to_string().as_bytes()),
            b64(signature)
        )
    };
    // HS256 on the RSA key's kid, with its public key as the HMAC secret (with and without the
    // trailing newline, as an attacker would try both).
    for secret in [RSA_PUBLIC_PEM, RSA_PUBLIC_PEM.trim_end()] {
        assert_native_rejected(&setup, &pool, |nonce| {
            let mut header = Header::new(Algorithm::HS256);
            header.kid = Some(RSA_KID.into());
            jsonwebtoken::encode(
                &header,
                &fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce))),
                &EncodingKey::from_secret(secret.as_bytes()),
            )
            .unwrap()
        })
        .await;
    }
    // `alg: none` (any spelling), with and without a signature.
    for alg in ["none", "None", "NONE"] {
        assert_native_rejected(&setup, &pool, |nonce| {
            let claims = fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce)));
            unsigned(json!({"alg": alg, "kid": RSA_KID}), &claims, b"")
        })
        .await;
    }
    // ES256 on the RSA key's kid, signed by the EC key Apple did publish.
    assert_native_rejected(&setup, &pool, |nonce| {
        let claims = fake.claims("001.x", BUNDLE_ID, Some(&sha256_hex(nonce)));
        let state = fake.state.lock().unwrap();
        sign_es256(RSA_KID, &state.signing, &claims)
    })
    .await;
}

#[sqlx::test(migrations = false)]
async fn a_code_for_another_apple_id_rejected(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let (ceremony, nonce) = begin_native(&setup.hub).await;
    let answer = setup
        .hub
        .post(
            NATIVE,
            Some(&json!({
                "ceremonyId": ceremony,
                "identityToken": setup.fake.token("001.me", BUNDLE_ID, Some(&sha256_hex(&nonce))),
                "authorizationCode": setup.fake.code("001.someone-else", BUNDLE_ID, None),
                "device": device("iPhone", "ios"),
            })),
        )
        .await;
    assert_eq!(answer.code(), "credential_rejected", "{}", answer.body);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);
    // An unknown code too.
    let (ceremony, nonce) = begin_native(&setup.hub).await;
    let answer = setup
        .hub
        .post(
            NATIVE,
            Some(&json!({
                "ceremonyId": ceremony,
                "identityToken": setup.fake.token("001.me", BUNDLE_ID, Some(&sha256_hex(&nonce))),
                "authorizationCode": "c.never-issued",
                "device": device("iPhone", "ios"),
            })),
        )
        .await;
    assert_eq!(answer.code(), "credential_rejected", "{}", answer.body);
}

#[sqlx::test(migrations = false)]
async fn unknown_kid_refetches_jwks_once(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    assert_eq!(setup.fake.calls(|c| c.jwks_fetches), 0);

    // The first token's kid is unknown to the empty cache: one fetch, and it verifies.
    let up = native(&setup, "001.k", EC_KID, None).await;
    assert_eq!(up.status, StatusCode::OK, "{}", up.body);
    assert_eq!(setup.fake.calls(|c| c.jwks_fetches), 1);
    // A kid in that set needs no fetch.
    let again = native(&setup, "001.k", RSA_KID, None).await;
    assert_eq!(again.status, StatusCode::OK, "{}", again.body);
    assert_eq!(setup.fake.calls(|c| c.jwks_fetches), 1);

    // Apple rotates in a key. Within the minute an unknown kid is refused without fetching
    // again, however often it is tried (the unit test in `apple.rs` covers the fetch a minute
    // later).
    let (rotated, _) = ec_key();
    setup
        .fake
        .state
        .lock()
        .unwrap()
        .keys
        .push(ec_jwk("ec-2", &rotated));
    for _ in 0..3 {
        let (ceremony, nonce) = begin_native(&setup.hub).await;
        let token = sign_es256(
            "ec-2",
            &rotated,
            &setup
                .fake
                .claims("001.k", BUNDLE_ID, Some(&sha256_hex(&nonce))),
        );
        let answer = setup
            .hub
            .post(
                NATIVE,
                Some(&json!({
                    "ceremonyId": ceremony, "identityToken": token,
                    "authorizationCode": setup.fake.code("001.k", BUNDLE_ID, None),
                    "device": device("iPhone", "ios"),
                })),
            )
            .await;
        assert_eq!(answer.code(), "credential_rejected", "{}", answer.body);
    }
    assert_eq!(setup.fake.calls(|c| c.jwks_fetches), 1);
}

// ---- The web flow ----

#[sqlx::test(migrations = false)]
async fn web_flow_start_redirects_with_state_and_nonce(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let (_, hash) = new_verifier();
    let begun = hub
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app"})),
        )
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let ceremony = begun.body["ceremonyId"].as_str().unwrap();
    let nonce = begun.body["nonce"].as_str().unwrap();

    let start = format!("/v1/auth/apple/start?ceremony={ceremony}");
    let started = hub.get(&start, None).await;
    let target = location(&started);
    let url = Url::parse(&target).unwrap();
    assert_eq!(
        format!("{}{}", url.origin().ascii_serialization(), url.path()),
        format!("{}/auth/authorize", setup.fake.base)
    );
    let params = query(&target);
    let expected: HashMap<String, String> = [
        ("client_id", SERVICES_ID.to_string()),
        ("redirect_uri", CALLBACK_URL.to_string()),
        ("response_type", "code id_token".to_string()),
        ("response_mode", "form_post".to_string()),
        ("scope", "name email".to_string()),
        ("state", ceremony.to_string()),
        ("nonce", sha256_hex(nonce)),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_string(), v))
    .collect();
    assert_eq!(params, expected);
    // Spaces are %20, as Apple's documentation spells them.
    assert!(url
        .query()
        .unwrap()
        .contains("response_type=code%20id_token"));
    assert!(
        !target.contains(&hash),
        "the verifier hash stays on the hub"
    );

    // Starting does not use the ceremony up (a reloaded page starts again).
    assert_eq!(hub.get(&start, None).await.status, StatusCode::FOUND);

    // A native ceremony, an unknown one, and a malformed query cannot start.
    let (native_ceremony, _) = begin_native(hub).await;
    for path in [
        format!(
            "/v1/auth/apple/start?ceremony={}",
            native_ceremony.as_str().unwrap()
        ),
        format!("/v1/auth/apple/start?ceremony={}", Uuid::new_v4()),
    ] {
        let answer = hub.get(&path, None).await;
        assert_eq!(answer.code(), "ceremony_expired", "{path}: {}", answer.body);
    }
    for path in [
        "/v1/auth/apple/start".to_string(),
        "/v1/auth/apple/start?ceremony=nope".to_string(),
        format!("{start}&verifierHash={hash}"),
    ] {
        let answer = hub.get(&path, None).await;
        assert_eq!(answer.code(), "invalid_request", "{path}: {}", answer.body);
    }

    // Begin's own validation: both fields or neither, a known scheme, a SHA-256 in hex.
    for body in [
        json!({"verifierHash": hash}),
        json!({"scheme": "b4app"}),
        json!({"verifierHash": hash, "scheme": "https"}),
        json!({"verifierHash": hash, "scheme": "B4APP"}),
        json!({"verifierHash": "abc", "scheme": "b4app"}),
        json!({"verifierHash": hash.to_uppercase(), "scheme": "b4app"}),
        json!({"verifierHash": hash, "scheme": "b4app", "other": 1}),
    ] {
        let answer = hub.post(BEGIN, Some(&body)).await;
        assert_eq!(answer.code(), "invalid_request", "{body}: {}", answer.body);
    }
    // No body at all is a native ceremony.
    assert_eq!(hub.post(BEGIN, None).await.status, StatusCode::OK);
}

/// D-114: the web flow hands back only to the hub's configured scheme. Another flavour's scheme
/// is refused at begin, for a sign-in and a link, and no ceremony is made for it.
#[sqlx::test(migrations = false)]
async fn web_begin_refuses_another_flavours_scheme(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let token = token_of(&passkey_account(hub).await).to_string();
    let (_, hash) = new_verifier();
    for scheme in ["b4app-beta", "b4app-local"] {
        let body = json!({"verifierHash": hash, "scheme": scheme});
        for answer in [
            hub.post(BEGIN, Some(&body)).await,
            authed(hub, "POST", LINK, Some(&body), &token).await,
        ] {
            assert_eq!(answer.status, StatusCode::BAD_REQUEST, "{}", answer.body);
            assert_eq!(answer.code(), "invalid_request");
            let message = answer.body["error"]["message"].as_str().unwrap();
            assert!(
                message.contains("only to the b4app app") && message.contains(scheme),
                "{message}"
            );
        }
    }
    assert_eq!(
        count(
            &pool,
            "SELECT count(*) FROM auth_ceremonies WHERE kind IN ('apple', 'apple_link')"
        )
        .await,
        0
    );
}

/// A hub configured for another flavour redirects there, and refuses the others.
#[sqlx::test(migrations = false)]
async fn the_callback_redirects_to_the_configured_scheme(pool: PgPool) {
    let fake = FakeApple::start().await;
    let (admin, app) = common::migrated(&pool).await;
    let mut config = apple_config(&fake, Signup::Open);
    config.apple.as_mut().unwrap().callback = Some(AppleCallback::Scheme("b4app-beta".into()));
    let setup = Setup {
        admin,
        hub: Hub::start(app, config).await,
        fake,
    };
    let hub = &setup.hub;
    let (verifier, hash) = new_verifier();
    let refused = hub
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app"})),
        )
        .await;
    assert_eq!(refused.code(), "invalid_request", "{}", refused.body);

    let (ceremony, nonce_claim) = begin_web(hub, BEGIN, None, &hash, "b4app-beta").await;
    let posted = apple_posts(&setup, &ceremony, &nonce_claim, "001.beta", None).await;
    let handoff = handoff_in(&location(&posted), "b4app-beta");
    let redeemed = redeem(hub, &handoff, &verifier).await;
    assert_eq!(redeemed.status, StatusCode::OK, "{}", redeemed.body);
}

/// D-160: a hub with `B4HUB_APPLE_CALLBACK_URL` hands the result back to that https URL, which
/// only the app associated with the site can take back; an app that cannot is refused at begin.
#[sqlx::test(migrations = false)]
async fn a_hub_with_a_callback_url_hands_back_there(pool: PgPool) {
    const BACK: &str = "https://test.b4.run/app/auth/apple";
    let fake = FakeApple::start().await;
    let (admin, app) = common::migrated(&pool).await;
    let mut config = apple_config(&fake, Signup::Open);
    config.apple.as_mut().unwrap().callback = Some(AppleCallback::Url(Url::parse(BACK).unwrap()));
    let setup = Setup {
        admin,
        hub: Hub::start(app, config).await,
        fake,
    };
    let hub = &setup.hub;
    let (verifier, hash) = new_verifier();

    // An app that can take back only its scheme is told to update, and no ceremony is made.
    let old_app = hub
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app-beta"})),
        )
        .await;
    assert_eq!(old_app.code(), "invalid_request", "{}", old_app.body);
    let message = old_app.body["error"]["message"].as_str().unwrap();
    assert!(
        message.contains(BACK) && message.contains("update the app"),
        "{message}"
    );
    let declined = hub
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app-beta", "httpsCallback": false})),
        )
        .await;
    assert_eq!(declined.code(), "invalid_request", "{}", declined.body);
    assert_eq!(
        count(
            &pool,
            "SELECT count(*) FROM auth_ceremonies WHERE kind LIKE 'apple%'"
        )
        .await,
        0
    );
    // `httpsCallback` alone is not a web flow.
    let alone = hub.post(BEGIN, Some(&json!({"httpsCallback": true}))).await;
    assert_eq!(alone.code(), "invalid_request", "{}", alone.body);

    let begun = hub
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app-beta", "httpsCallback": true})),
        )
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    assert_eq!(begun.body["callback"], BACK);
    let ceremony = begun.body["ceremonyId"].as_str().unwrap().to_string();
    let started = hub
        .get(&format!("/v1/auth/apple/start?ceremony={ceremony}"), None)
        .await;
    let nonce_claim = query(&location(&started))["nonce"].clone();

    let posted = apple_posts(&setup, &ceremony, &nonce_claim, "001.https", None).await;
    let target = location(&posted);
    let handoff = target
        .strip_prefix(&format!("{BACK}?handoff="))
        .unwrap_or_else(|| panic!("{target} is not a handoff to {BACK}"));
    let redeemed = redeem(hub, handoff, &verifier).await;
    assert_eq!(redeemed.status, StatusCode::OK, "{}", redeemed.body);

    // A cancel comes back to the same URL.
    let (_, hash) = new_verifier();
    let begun = hub
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app-beta", "httpsCallback": true})),
        )
        .await;
    let ceremony = begun.body["ceremonyId"].as_str().unwrap().to_string();
    let cancelled = hub
        .post_form(
            CALLBACK,
            &[("state", &ceremony), ("error", "user_cancelled_authorize")],
        )
        .await;
    assert_eq!(location(&cancelled), format!("{BACK}?error=cancelled"));

    // A native begin names no callback.
    let native = hub.post(BEGIN, None).await;
    assert_eq!(native.status, StatusCode::OK, "{}", native.body);
    assert!(native.body.get("callback").is_none(), "{}", native.body);
}

#[sqlx::test(migrations = false)]
async fn callback_exchanges_and_redirects_to_scheme_with_handoff(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, BEGIN, None, &hash, "b4app").await;

    let user = r#"{"name":{"firstName":"Bea","lastName":"Beta"},"email":"bea@example.test"}"#;
    let token = setup.fake.token("001.bea", SERVICES_ID, Some(&nonce_claim));
    let code = setup.fake.code("001.bea", SERVICES_ID, Some(CALLBACK_URL));
    // A scheme in the post is ignored: the redirect goes to the hub's one scheme.
    let posted = hub
        .post_form(
            CALLBACK,
            &[
                ("state", &ceremony),
                ("code", &code),
                ("id_token", &token),
                ("user", user),
                ("scheme", "evil"),
            ],
        )
        .await;
    let target = location(&posted);
    let handoff = handoff_in(&target, "b4app");
    assert_eq!(handoff.len(), 43, "{target}");
    // An unredeemed sign-up changes nothing: no user, org, identity, or device, and the code is
    // not exchanged until the verifier comes with the handoff.
    for table in ["users", "orgs", "user_identities", "devices"] {
        assert_eq!(
            count(&pool, &format!("SELECT count(*) FROM {table}")).await,
            0,
            "{table}"
        );
    }
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
    // What the handoff carries is sealed: neither the code nor the Apple ID is readable.
    let pending: Vec<u8> = sqlx::query_scalar("SELECT pending FROM auth_handoffs")
        .fetch_one(&setup.admin.pool)
        .await
        .unwrap();
    for plain in [code.as_bytes(), b"001.bea".as_slice()] {
        assert!(!pending.windows(plain.len()).any(|w| w == plain));
    }

    let session = redeem(hub, &handoff, &verifier).await;
    assert_eq!(session.status, StatusCode::OK, "{}", session.body);
    assert_eq!(
        setup.fake.calls(|c| c.exchanges.clone()),
        [(SERVICES_ID.to_string(), Some(CALLBACK_URL.to_string()))]
    );
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 1);
    assert_eq!(session.body["needsOnboarding"], true);
    assert_eq!(session.body["user"]["displayName"], "Bea Beta");
    let me = hub.get("/v1/me", Some(token_of(&session.body))).await;
    assert_eq!(me.body["platform"], "macos");
    assert_eq!(me.body["identities"][0]["kind"], "apple");

    // Apple's post is single use: the ceremony is gone.
    let replay = hub
        .post_form(
            CALLBACK,
            &[("state", &ceremony), ("code", &code), ("id_token", &token)],
        )
        .await;
    assert_eq!(replay.status, StatusCode::BAD_REQUEST);
    assert_eq!(replay.code(), "ceremony_expired");

    // Signing in again on the web finds the same account.
    let (verifier2, hash2) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, BEGIN, None, &hash2, "b4app").await;
    let target = location(&apple_posts(&setup, &ceremony, &nonce_claim, "001.bea", None).await);
    let again = redeem(hub, &handoff_in(&target, "b4app"), &verifier2).await;
    assert_eq!(again.status, StatusCode::OK, "{}", again.body);
    assert_eq!(again.body["user"], session.body["user"]);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 1);
}

#[sqlx::test(migrations = false)]
async fn callback_failures_redirect_with_an_error(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;

    // A token that does not verify.
    let (_, hash) = new_verifier();
    let (ceremony, _) = begin_web(hub, BEGIN, None, &hash, "b4app").await;
    let wrong = apple_posts(&setup, &ceremony, &sha256_hex("not it"), "001.f", None).await;
    assert_eq!(location(&wrong), "b4app://auth?error=credential_rejected");

    // A native-audience token posted to the web flow.
    let (ceremony, nonce_claim) = begin_web(hub, BEGIN, None, &hash, "b4app").await;
    let token = setup.fake.token("001.f", BUNDLE_ID, Some(&nonce_claim));
    let posted = hub
        .post_form(
            CALLBACK,
            &[("state", &ceremony), ("code", "c.x"), ("id_token", &token)],
        )
        .await;
    assert_eq!(location(&posted), "b4app://auth?error=credential_rejected");

    // The person cancelled on Apple's page.
    let (ceremony, _) = begin_web(hub, BEGIN, None, &hash, "b4app").await;
    let cancelled = hub
        .post_form(
            CALLBACK,
            &[("state", &ceremony), ("error", "user_cancelled_authorize")],
        )
        .await;
    assert_eq!(location(&cancelled), "b4app://auth?error=cancelled");

    // An unknown state cannot be redirected anywhere.
    let lost = hub
        .post_form(CALLBACK, &[("state", &Uuid::new_v4().to_string())])
        .await;
    assert_eq!(lost.code(), "ceremony_expired");
    let lost = hub.post_form(CALLBACK, &[("code", "c.x")]).await;
    assert_eq!(lost.code(), "invalid_request");

    // A native ceremony's id is not a web state.
    let (native_ceremony, _) = begin_native(hub).await;
    let lost = hub
        .post_form(CALLBACK, &[("state", native_ceremony.as_str().unwrap())])
        .await;
    assert_eq!(lost.code(), "ceremony_expired");

    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);
}

#[sqlx::test(migrations = false)]
async fn callback_new_sub_when_signup_closed_redirects_signup_closed(pool: PgPool) {
    let setup = setup(&pool, Signup::Closed).await;
    let (_, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(&setup.hub, BEGIN, None, &hash, "b4app").await;
    let posted = apple_posts(&setup, &ceremony, &nonce_claim, "001.new", None).await;
    assert_eq!(location(&posted), "b4app://auth?error=signup_closed");
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
}

/// A web sign-up for `sub` up to the redirect; answers the handoff and its verifier.
async fn web_handoff(setup: &Setup, sub: &str) -> (String, String) {
    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(&setup.hub, BEGIN, None, &hash, "b4app").await;
    let target = location(&apple_posts(setup, &ceremony, &nonce_claim, sub, None).await);
    (handoff_in(&target, "b4app"), verifier)
}

#[sqlx::test(migrations = false)]
async fn handoff_requires_verifier(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let (handoff, verifier) = web_handoff(&setup, "001.h").await;

    // A wrong verifier, or the hash in place of the verifier, is refused like an unknown code...
    for wrong in [b64(&random::<32>()), sha256_hex(&verifier)] {
        let answer = redeem(&setup.hub, &handoff, &wrong).await;
        assert_eq!(answer.status, StatusCode::BAD_REQUEST, "{}", answer.body);
        assert_eq!(answer.code(), "ceremony_expired");
    }
    let answer = redeem(&setup.hub, &b64(&random::<32>()), &verifier).await;
    assert_eq!(answer.code(), "ceremony_expired");
    // ...and validated before it is looked up.
    let short = redeem(&setup.hub, &handoff, "short").await;
    assert_eq!(short.code(), "invalid_request");
    let no_device = setup
        .hub
        .post(
            HANDOFF,
            Some(&json!({"handoff": handoff, "verifier": verifier})),
        )
        .await;
    assert_eq!(no_device.code(), "invalid_request");

    // The rightful holder still redeems it.
    let answer = redeem(&setup.hub, &handoff, &verifier).await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
}

#[sqlx::test(migrations = false)]
async fn the_code_is_exchanged_and_checked_at_the_handoff(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    // Apple's post carries a code for another Apple ID: the callback cannot tell (it does not
    // exchange), the handoff can.
    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, BEGIN, None, &hash, "b4app").await;
    let token = setup.fake.token("001.me", SERVICES_ID, Some(&nonce_claim));
    let code = setup
        .fake
        .code("001.someone-else", SERVICES_ID, Some(CALLBACK_URL));
    let posted = hub
        .post_form(
            CALLBACK,
            &[("state", &ceremony), ("code", &code), ("id_token", &token)],
        )
        .await;
    let handoff = handoff_in(&location(&posted), "b4app");
    let refused = redeem(hub, &handoff, &verifier).await;
    assert_eq!(refused.code(), "credential_rejected", "{}", refused.body);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);

    // An exchange answer without an identity token is refused too.
    setup.fake.state.lock().unwrap().omit_id_token = true;
    let (handoff, verifier) = web_handoff(&setup, "001.me").await;
    let refused = redeem(hub, &handoff, &verifier).await;
    assert_eq!(refused.code(), "credential_rejected", "{}", refused.body);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);

    // Sign-up closing between the callback and the handoff is respected.
    setup.fake.state.lock().unwrap().omit_id_token = false;
    let (handoff, verifier) = web_handoff(&setup, "001.me").await;
    let mut closed = apple_config(&setup.fake, Signup::Closed);
    closed.secret_key = setup.hub.state.config.secret_key;
    let closed = Hub::start(setup.hub.state.db.clone(), closed).await;
    let refused = redeem(&closed, &handoff, &verifier).await;
    assert_eq!(refused.code(), "signup_closed", "{}", refused.body);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);
}

#[sqlx::test(migrations = false)]
async fn handoff_single_use(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let (handoff, verifier) = web_handoff(&setup, "001.once").await;
    let first = redeem(&setup.hub, &handoff, &verifier).await;
    assert_eq!(first.status, StatusCode::OK, "{}", first.body);
    let second = redeem(&setup.hub, &handoff, &verifier).await;
    assert_eq!(second.code(), "ceremony_expired");
    assert_eq!(count(&pool, "SELECT count(*) FROM device_tokens").await, 1);
}

#[sqlx::test(migrations = false)]
async fn handoff_concurrent_one_token(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    for round in 0..3 {
        let (handoff, verifier) = web_handoff(&setup, &format!("001.race{round}")).await;
        let (one, two) = tokio::join!(
            redeem(&setup.hub, &handoff, &verifier),
            redeem(&setup.hub, &handoff, &verifier)
        );
        let mut statuses = [one.status, two.status];
        statuses.sort();
        assert_eq!(
            statuses,
            [StatusCode::OK, StatusCode::BAD_REQUEST],
            "{} / {}",
            one.body,
            two.body
        );
        let loser = if one.status == StatusCode::OK {
            &two
        } else {
            &one
        };
        assert_eq!(loser.code(), "ceremony_expired");
    }
    assert_eq!(count(&pool, "SELECT count(*) FROM device_tokens").await, 3);
}

// ---- What the hub keeps, and deletion ----

async fn stored_refresh(admin: &Db) -> Vec<(Uuid, Vec<u8>)> {
    sqlx::query_as(
        "SELECT id, apple_refresh_token_enc FROM user_identities \
         WHERE kind = 'apple' ORDER BY created_at",
    )
    .fetch_all(&admin.pool)
    .await
    .unwrap()
}

#[sqlx::test(migrations = false)]
async fn refresh_token_stored_encrypted(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let key = setup.hub.state.config.secret_key;
    let up = native(&setup, "001.enc", EC_KID, None).await;
    assert_eq!(up.status, StatusCode::OK, "{}", up.body);

    let issued = setup.fake.calls(|c| c.refresh_tokens.clone());
    let stored = stored_refresh(&setup.admin).await;
    assert_eq!(stored.len(), 1);
    let (identity_id, sealed) = &stored[0];
    assert_ne!(sealed.as_slice(), issued[0].as_bytes());
    assert!(!sealed
        .windows(issued[0].len())
        .any(|w| w == issued[0].as_bytes()));
    let grant = open_refresh_token(&key, *identity_id, sealed).unwrap();
    assert_eq!(grant.refresh_token, issued[0]);
    assert_eq!(grant.client_id, BUNDLE_ID);
    // Sealed to its row: under another row's id it does not open.
    assert!(open_refresh_token(&key, Uuid::new_v4(), sealed).is_err());

    // A sign-in keeps the newest refresh token.
    let again = native(&setup, "001.enc", EC_KID, None).await;
    assert_eq!(again.status, StatusCode::OK, "{}", again.body);
    let issued = setup.fake.calls(|c| c.refresh_tokens.clone());
    let stored = stored_refresh(&setup.admin).await;
    let grant = open_refresh_token(&key, stored[0].0, &stored[0].1).unwrap();
    assert_eq!(grant.refresh_token, issued[1]);
}

/// A web sign-up for `sub` through its handoff, from a Mac; answers the session.
async fn web_sign_up(setup: &Setup, sub: &str) -> Value {
    let (handoff, verifier) = web_handoff(setup, sub).await;
    let session = redeem(&setup.hub, &handoff, &verifier).await;
    assert_eq!(session.status, StatusCode::OK, "{}", session.body);
    session.body
}

#[sqlx::test(migrations = false)]
async fn delete_revokes_at_apple(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    // One account from the iPhone (its token issued to the bundle id), one from the Mac (to the
    // Services ID).
    let phone = native(&setup, "001.del", EC_KID, None).await;
    assert_eq!(phone.status, StatusCode::OK, "{}", phone.body);
    let phone = token_of(&phone.body).to_string();
    let mac = web_sign_up(&setup, "001.del2").await;
    let mac = token_of(&mac).to_string();
    let issued = setup.fake.calls(|c| c.refresh_tokens.clone());
    assert_eq!(issued.len(), 2);

    // Apple refuses: nothing is deleted.
    setup.fake.state.lock().unwrap().fail_revoke = true;
    let failed = stepped(hub, "DELETE", "/v1/me", None, &phone).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    assert_eq!(hub.get("/v1/me", Some(&phone)).await.status, StatusCode::OK);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 2);

    setup.fake.state.lock().unwrap().fail_revoke = false;
    setup.fake.state.lock().unwrap().calls.revoked.clear();
    for token in [&phone, &mac] {
        let deleted = stepped(hub, "DELETE", "/v1/me", None, token).await;
        assert_eq!(deleted.status, StatusCode::NO_CONTENT, "{}", deleted.body);
        assert_eq!(
            hub.get("/v1/me", Some(token)).await.status,
            StatusCode::UNAUTHORIZED
        );
    }
    assert_eq!(
        setup.fake.calls(|c| c.revoked.clone()),
        [
            (BUNDLE_ID.to_string(), issued[0].clone()),
            (SERVICES_ID.to_string(), issued[1].clone()),
        ]
    );
    assert_eq!(setup.fake.calls(|c| c.bad_secrets), 0);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 0);
}

#[sqlx::test(migrations = false)]
async fn delete_with_a_token_that_does_not_open_revokes_nothing(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let up = native(&setup, "001.a", EC_KID, None).await;
    let token = token_of(&up.body).to_string();
    // A second Apple identity written straight to the store (the routes allow one per account),
    // holding the first row's sealed token, which does not open under its own id. It sorts after
    // the good one, so a revoke-as-you-go loop would revoke the good token before failing.
    let principal = accounts::find_by_apple_sub(&setup.hub.state.db, "001.a")
        .await
        .unwrap()
        .unwrap();
    let stored = stored_refresh(&setup.admin).await;
    accounts::add_identity(
        &setup.hub.state.db,
        principal,
        Identity::Apple {
            id: b4hub_core::ids::new_uuid(),
            sub: "001.b".into(),
            email: None,
            refresh_enc: Some(stored[0].1.clone()),
        },
    )
    .await
    .unwrap();

    let failed = stepped(&setup.hub, "DELETE", "/v1/me", None, &token).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    // The good token was not revoked either.
    assert!(setup.fake.calls(|c| c.revoked.is_empty()));
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 1);
}

#[sqlx::test(migrations = false)]
async fn delete_on_a_hub_without_apple_cannot_revoke_and_deletes_nothing(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let up = native(&setup, "001.later", EC_KID, None).await;
    let token = token_of(&up.body).to_string();
    // The same database, served later by a hub whose Apple configuration was removed.
    let mut config = common::config(Signup::Open);
    config.secret_key = setup.hub.state.config.secret_key;
    let bare = Hub::start(setup.hub.state.db.clone(), config).await;
    let failed = stepped(&bare, "DELETE", "/v1/me", None, &token).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 1);
    assert!(setup.fake.calls(|c| c.revoked.is_empty()));
}

// ---- Unlinking ----

/// Links the Apple ID `sub` natively to the account `token` (the iPhone's flow); answers the new
/// identity's id.
async fn native_link(setup: &Setup, token: &str, sub: &str) -> String {
    let hub = &setup.hub;
    let begun = stepped(hub, "POST", LINK, Some(&json!({})), token).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let nonce = begun.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token(sub, BUNDLE_ID, Some(&sha256_hex(nonce))),
        "authorizationCode": setup.fake.code(sub, BUNDLE_ID, None),
    });
    let identity = authed(hub, "POST", LINK_NATIVE, Some(&body), token).await;
    assert_eq!(identity.status, StatusCode::OK, "{}", identity.body);
    identity.body["id"].as_str().unwrap().to_string()
}

fn unlink_path(id: &str) -> String {
    format!("/v1/me/identities/{id}")
}

#[sqlx::test(migrations = false)]
async fn unlinking_an_apple_id_revokes_it_at_apple_first(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let token = token_of(&passkey_account(hub).await).to_string();
    let apple_id = native_link(&setup, &token, "001.unlink").await;
    let issued = setup.fake.calls(|c| c.refresh_tokens.clone());
    assert_eq!(issued.len(), 1);

    // Apple refuses: the Apple ID stays linked, and the request can be retried.
    setup.fake.state.lock().unwrap().fail_revoke = true;
    let failed = stepped(hub, "DELETE", &unlink_path(&apple_id), None, &token).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    assert_eq!(kinds(hub, &token).await, ["passkey", "apple"]);
    assert_eq!(stored_refresh(&setup.admin).await.len(), 1);

    setup.fake.state.lock().unwrap().fail_revoke = false;
    setup.fake.state.lock().unwrap().calls.revoked.clear();
    let removed = stepped(hub, "DELETE", &unlink_path(&apple_id), None, &token).await;
    assert_eq!(removed.status, StatusCode::NO_CONTENT, "{}", removed.body);
    assert_eq!(kinds(hub, &token).await, ["passkey"]);
    // Revoked once, as the client id it was issued to, before the row (and the token) went.
    assert_eq!(
        setup.fake.calls(|c| c.revoked.clone()),
        [(BUNDLE_ID.to_string(), issued[0].clone())]
    );
    assert_eq!(setup.fake.calls(|c| c.bad_secrets), 0);
    assert!(stored_refresh(&setup.admin).await.is_empty());

    // Deleting the account afterwards has nothing left to revoke, and nothing was lost to it.
    let deleted = stepped(hub, "DELETE", "/v1/me", None, &token).await;
    assert_eq!(deleted.status, StatusCode::NO_CONTENT, "{}", deleted.body);
    assert_eq!(setup.fake.calls(|c| c.revoked.len()), 1);
}

#[sqlx::test(migrations = false)]
async fn unlinking_checks_ownership_and_the_last_identity_before_revoking(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    // An Apple-only account: its one identity cannot be removed, and is not revoked trying.
    let up = native(&setup, "001.only", EC_KID, None).await;
    let only_token = token_of(&up.body).to_string();
    let me = hub.get("/v1/me", Some(&only_token)).await;
    let only = me.body["identities"][0]["id"].as_str().unwrap().to_string();
    let refused = stepped(hub, "DELETE", &unlink_path(&only), None, &only_token).await;
    assert_eq!(refused.code(), "last_identity", "{}", refused.body);
    // Another account cannot unlink it either.
    let stranger = token_of(&passkey_account(hub).await).to_string();
    let refused = stepped(hub, "DELETE", &unlink_path(&only), None, &stranger).await;
    assert_eq!(refused.code(), "not_found", "{}", refused.body);
    assert!(setup.fake.calls(|c| c.revoked.is_empty()));
    assert_eq!(stored_refresh(&setup.admin).await.len(), 1);
}

#[sqlx::test(migrations = false)]
async fn unlinking_with_a_token_that_does_not_open_revokes_and_removes_nothing(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let token = token_of(&passkey_account(hub).await).to_string();
    let apple_id = native_link(&setup, &token, "001.sealed").await;
    // The sealed token is overwritten with one sealed to another row, so it does not open here.
    let id = Uuid::parse_str(&apple_id).unwrap();
    let other = b4hub::apple::seal_refresh_token(
        &hub.state.config.secret_key,
        Uuid::new_v4(),
        &b4hub::apple::AppleGrant {
            client_id: BUNDLE_ID.into(),
            refresh_token: "r.elsewhere".into(),
        },
    )
    .unwrap();
    sqlx::query("UPDATE user_identities SET apple_refresh_token_enc = $2 WHERE id = $1")
        .bind(id)
        .bind(other)
        .execute(&setup.admin.pool)
        .await
        .unwrap();

    let failed = stepped(hub, "DELETE", &unlink_path(&apple_id), None, &token).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    assert!(setup.fake.calls(|c| c.revoked.is_empty()));
    assert_eq!(kinds(hub, &token).await, ["passkey", "apple"]);
}

#[sqlx::test(migrations = false)]
async fn unlinking_on_a_hub_without_apple_cannot_revoke_and_removes_nothing(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let token = token_of(&passkey_account(&setup.hub).await).to_string();
    let apple_id = native_link(&setup, &token, "001.later").await;
    // The same database, served later by a hub whose Apple configuration was removed: as
    // deleting the account, unlinking fails rather than drop a grant it cannot revoke.
    let mut config = common::config(Signup::Open);
    config.secret_key = setup.hub.state.config.secret_key;
    let bare = Hub::start(setup.hub.state.db.clone(), config).await;
    let failed = stepped(&bare, "DELETE", &unlink_path(&apple_id), None, &token).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    assert_eq!(kinds(&bare, &token).await, ["passkey", "apple"]);
    assert!(setup.fake.calls(|c| c.revoked.is_empty()));
}

// ---- Linking ----

/// Signs up with a new passkey on a Mac; answers the session.
async fn passkey_account(hub: &Hub) -> Value {
    let mut authenticator = Authenticator::new(ORIGIN);
    let begun = hub.post("/v1/auth/passkey/begin", None).await;
    let attestation = authenticator.register(&begun.body["registration"]);
    let session = hub
        .post(
            "/v1/auth/passkey/finish",
            Some(
                &json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation,
                         "device": device("Brian's MacBook Pro", "macos")}),
            ),
        )
        .await;
    assert_eq!(session.status, StatusCode::OK, "{}", session.body);
    session.body
}

async fn kinds(hub: &Hub, token: &str) -> Vec<String> {
    let me = hub.get("/v1/me", Some(token)).await;
    me.body["identities"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["kind"].as_str().unwrap().to_string())
        .collect()
}

/// A web link for the account `token` up to the redirect: Apple's page completed by `sub`.
/// Answers the handoff and its verifier.
async fn web_link_handoff(setup: &Setup, token: &str, sub: &str) -> (String, String) {
    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(&setup.hub, LINK, Some(token), &hash, "b4app").await;
    let target = location(&apple_posts(setup, &ceremony, &nonce_claim, sub, None).await);
    (handoff_in(&target, "b4app"), verifier)
}

async fn redeem_link(hub: &Hub, token: &str, handoff: &str, verifier: &str) -> Answer {
    authed(
        hub,
        "POST",
        LINK_HANDOFF,
        Some(&json!({"handoff": handoff, "verifier": verifier})),
        token,
    )
    .await
}

#[sqlx::test(migrations = false)]
async fn link_apple_to_passkey_account(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let session = passkey_account(hub).await;
    let token = token_of(&session).to_string();

    // The Mac links on the web: nothing changes until the linking device redeems the handoff.
    let (handoff, verifier) = web_link_handoff(&setup, &token, "001.link").await;
    assert_eq!(kinds(hub, &token).await, ["passkey"]);
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
    let identity = redeem_link(hub, &token, &handoff, &verifier).await;
    assert_eq!(identity.status, StatusCode::OK, "{}", identity.body);
    assert_eq!(identity.body["kind"], "apple");
    assert_eq!(identity.body["name"], "001.link@privaterelay.appleid.com");
    assert_eq!(
        setup.fake.calls(|c| c.exchanges.clone()),
        [(SERVICES_ID.to_string(), Some(CALLBACK_URL.to_string()))]
    );
    assert_eq!(count(&pool, "SELECT count(*) FROM device_tokens").await, 1);
    assert_eq!(kinds(hub, &token).await, ["passkey", "apple"]);
    // Single use.
    let again = redeem_link(hub, &token, &handoff, &verifier).await;
    assert_eq!(again.code(), "ceremony_expired", "{}", again.body);

    // Signing in with that Apple ID now reaches the passkey's account.
    let apple = native(&setup, "001.link", EC_KID, None).await;
    assert_eq!(apple.status, StatusCode::OK, "{}", apple.body);
    assert_eq!(apple.body["org"], session["org"]);
    assert_eq!(apple.body["user"], session["user"]);

    // Linking needs a device token.
    let anonymous = hub.post(LINK, Some(&json!({}))).await;
    assert_eq!(anonymous.status, StatusCode::UNAUTHORIZED);
    let anonymous = hub
        .post(
            LINK_HANDOFF,
            Some(&json!({"handoff": handoff, "verifier": verifier})),
        )
        .await;
    assert_eq!(anonymous.status, StatusCode::UNAUTHORIZED);
}

#[sqlx::test(migrations = false)]
async fn link_natively_and_its_refusals(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let token = token_of(&passkey_account(hub).await).to_string();

    // Linking an Apple ID adds a sign-in method, so it needs a step-up, asked for at the begin.
    let refused = authed(hub, "POST", LINK, Some(&json!({})), &token).await;
    assert_eq!(refused.status, StatusCode::FORBIDDEN, "{}", refused.body);
    assert_eq!(refused.code(), "step_up_required");

    // The iPhone links natively; the answer is the new identity.
    let begun = stepped(hub, "POST", LINK, Some(&json!({})), &token).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let nonce = begun.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token("001.link2", BUNDLE_ID, Some(&sha256_hex(nonce))),
        "authorizationCode": setup.fake.code("001.link2", BUNDLE_ID, None),
    });
    let identity = authed(hub, "POST", LINK_NATIVE, Some(&body), &token).await;
    assert_eq!(identity.status, StatusCode::OK, "{}", identity.body);
    assert_eq!(identity.body["kind"], "apple");
    assert_eq!(identity.body["name"], "001.link2@privaterelay.appleid.com");

    // Another account cannot take an Apple ID that is already linked, and a sign-in ceremony
    // cannot finish a link (nor a link ceremony a sign-in).
    let other_token = token_of(&passkey_account(hub).await).to_string();
    let begun = stepped(hub, "POST", LINK, None, &other_token).await;
    let nonce = begun.body["nonce"].as_str().unwrap();
    let steal = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token("001.link2", BUNDLE_ID, Some(&sha256_hex(nonce))),
        "authorizationCode": setup.fake.code("001.link2", BUNDLE_ID, None),
    });
    let refused = authed(hub, "POST", LINK_NATIVE, Some(&steal), &other_token).await;
    assert_eq!(refused.code(), "credential_rejected", "{}", refused.body);

    let (sign_in_ceremony, nonce) = begin_native(hub).await;
    let crossed = json!({
        "ceremonyId": sign_in_ceremony,
        "identityToken": setup.fake.token("001.x", BUNDLE_ID, Some(&sha256_hex(&nonce))),
        "authorizationCode": setup.fake.code("001.x", BUNDLE_ID, None),
    });
    let refused = authed(hub, "POST", LINK_NATIVE, Some(&crossed), &other_token).await;
    assert_eq!(refused.code(), "ceremony_expired", "{}", refused.body);

    let begun = stepped(hub, "POST", LINK, None, &other_token).await;
    let nonce = begun.body["nonce"].as_str().unwrap();
    let crossed = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token("001.y", BUNDLE_ID, Some(&sha256_hex(nonce))),
        "authorizationCode": setup.fake.code("001.y", BUNDLE_ID, None),
        "device": device("iPhone", "ios"),
    });
    let refused = hub.post(NATIVE, Some(&crossed)).await;
    assert_eq!(refused.code(), "ceremony_expired", "{}", refused.body);
    assert_eq!(kinds(hub, &other_token).await, ["passkey"]);
}

#[sqlx::test(migrations = false)]
async fn unredeemed_link_creates_no_identity(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let token = token_of(&passkey_account(&setup.hub).await).to_string();
    let (_handoff, _verifier) = web_link_handoff(&setup, &token, "001.pending").await;
    assert_eq!(kinds(&setup.hub, &token).await, ["passkey"]);
    assert_eq!(
        count(
            &pool,
            "SELECT count(*) FROM user_identities WHERE kind = 'apple'"
        )
        .await,
        0
    );
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));
    // The Apple ID is still free: it signs up on its own.
    let own = native(&setup, "001.pending", EC_KID, None).await;
    assert_eq!(own.status, StatusCode::OK, "{}", own.body);
    assert_eq!(count(&pool, "SELECT count(*) FROM users").await, 2);
}

#[sqlx::test(migrations = false)]
async fn link_handoff_needs_the_linking_users_device(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let owner = token_of(&passkey_account(hub).await).to_string();
    let stranger = token_of(&passkey_account(hub).await).to_string();
    let (handoff, verifier) = web_link_handoff(&setup, &owner, "001.mine").await;

    // Another user's device, even holding the code and the verifier, cannot redeem it, and does
    // not use it up.
    let refused = redeem_link(hub, &stranger, &handoff, &verifier).await;
    assert_eq!(refused.status, StatusCode::UNAUTHORIZED, "{}", refused.body);
    assert_eq!(refused.code(), "credential_rejected");
    assert_eq!(kinds(hub, &stranger).await, ["passkey"]);
    // Nor does a wrong verifier on the right device.
    let wrong = redeem_link(hub, &owner, &handoff, &b64(&random::<32>())).await;
    assert_eq!(wrong.code(), "ceremony_expired", "{}", wrong.body);
    assert!(setup.fake.calls(|c| c.exchanges.is_empty()));

    let linked = redeem_link(hub, &owner, &handoff, &verifier).await;
    assert_eq!(linked.status, StatusCode::OK, "{}", linked.body);
    assert_eq!(kinds(hub, &owner).await, ["passkey", "apple"]);
}

#[sqlx::test(migrations = false)]
async fn auth_handoff_refuses_a_link_handoff(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let token = token_of(&passkey_account(hub).await).to_string();
    let (link_handoff, link_verifier) = web_link_handoff(&setup, &token, "001.l").await;

    // A link's handoff cannot sign a device in, and is not used up by trying.
    let refused = redeem(hub, &link_handoff, &link_verifier).await;
    assert_eq!(refused.status, StatusCode::UNAUTHORIZED, "{}", refused.body);
    assert_eq!(refused.code(), "credential_rejected");
    assert_eq!(count(&pool, "SELECT count(*) FROM device_tokens").await, 1);

    // Nor can a sign-in's handoff link.
    let (sign_in_handoff, sign_in_verifier) = web_handoff(&setup, "001.s").await;
    let refused = redeem_link(hub, &token, &sign_in_handoff, &sign_in_verifier).await;
    assert_eq!(refused.code(), "credential_rejected", "{}", refused.body);
    assert_eq!(kinds(hub, &token).await, ["passkey"]);

    // Each still works where it belongs.
    let linked = redeem_link(hub, &token, &link_handoff, &link_verifier).await;
    assert_eq!(linked.status, StatusCode::OK, "{}", linked.body);
    let signed_in = redeem(hub, &sign_in_handoff, &sign_in_verifier).await;
    assert_eq!(signed_in.status, StatusCode::OK, "{}", signed_in.body);
}

#[sqlx::test(migrations = false)]
async fn a_victim_completing_an_attackers_link_links_nothing(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    // Attacker A, signed in, begins a web link and keeps the verifier.
    let attacker = token_of(&passkey_account(hub).await).to_string();
    let (_verifier, hash) = new_verifier();
    let begun = stepped(
        hub,
        "POST",
        LINK,
        Some(&json!({"verifierHash": hash, "scheme": "b4app"})),
        &attacker,
    )
    .await;
    let ceremony = begun.body["ceremonyId"].as_str().unwrap().to_string();
    // A sends the start URL to victim V, whose browser follows it and completes Apple's genuine
    // page as V.
    let started = hub
        .get(&format!("/v1/auth/apple/start?ceremony={ceremony}"), None)
        .await;
    let nonce_claim = query(&location(&started))["nonce"].clone();
    let posted = apple_posts(&setup, &ceremony, &nonce_claim, "001.victim", None).await;
    // The handoff goes to V's browser, not to A.
    let _ = handoff_in(&location(&posted), "b4app");

    // Nothing was linked to A, and V's "Continue with Apple" makes V's own account.
    assert_eq!(kinds(hub, &attacker).await, ["passkey"]);
    let victim = native(&setup, "001.victim", EC_KID, None).await;
    assert_eq!(victim.status, StatusCode::OK, "{}", victim.body);
    let attacker_me = hub.get("/v1/me", Some(&attacker)).await;
    assert_ne!(victim.body["org"], attacker_me.body["org"]);
    assert_eq!(victim.body["needsOnboarding"], true);
}

#[sqlx::test(migrations = false)]
async fn a_second_apple_id_on_one_account_is_refused(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let up = native(&setup, "001.first", EC_KID, None).await;
    let token = token_of(&up.body).to_string();

    // Beginning a link, natively or on the web, is refused while the account has one.
    for body in [
        json!({}),
        json!({"verifierHash": new_verifier().1, "scheme": "b4app"}),
    ] {
        let refused = authed(hub, "POST", LINK, Some(&body), &token).await;
        assert_eq!(refused.status, StatusCode::CONFLICT, "{}", refused.body);
        assert_eq!(refused.code(), "apple_linked");
    }

    // A link begun before the first Apple ID arrived is refused at its finish too.
    let account = passkey_account(hub).await;
    let token = token_of(&account).to_string();
    let native_begun = stepped(hub, "POST", LINK, None, &token).await;
    let (handoff, verifier) = web_link_handoff(&setup, &token, "001.web").await;
    let nonce = native_begun.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": native_begun.body["ceremonyId"],
        "identityToken": setup.fake.token("001.native", BUNDLE_ID, Some(&sha256_hex(nonce))),
        "authorizationCode": setup.fake.code("001.native", BUNDLE_ID, None),
    });
    let first = authed(hub, "POST", LINK_NATIVE, Some(&body), &token).await;
    assert_eq!(first.status, StatusCode::OK, "{}", first.body);
    let second = redeem_link(hub, &token, &handoff, &verifier).await;
    assert_eq!(second.status, StatusCode::CONFLICT, "{}", second.body);
    assert_eq!(second.code(), "apple_linked");
    assert_eq!(kinds(hub, &token).await, ["passkey", "apple"]);
    // The refused one's code was never exchanged.
    assert_eq!(setup.fake.calls(|c| c.exchanges.len()), 2);
}

// ---- Step-up with the account's Apple ID (D-150) ----

/// A native Apple step-up for the device of `token`, as the Apple ID `sub`; answers the finish.
async fn native_step_up(setup: &Setup, token: &str, sub: &str) -> Answer {
    let hub = &setup.hub;
    let begun = authed(hub, "POST", STEP_UP, Some(&json!({})), token).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let nonce = begun.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token(sub, BUNDLE_ID, Some(&sha256_hex(nonce))),
    });
    authed(hub, "POST", STEP_UP_NATIVE, Some(&body), token).await
}

#[sqlx::test(migrations = false)]
async fn an_apple_only_account_steps_up_with_its_apple_id(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let up = native(&setup, "001.mine", EC_KID, None).await;
    let token = token_of(&up.body).to_string();
    let exchanges = setup.fake.calls(|c| c.exchanges.len());

    // Adding its first passkey needs a step-up, which only its Apple ID can give.
    let refused = authed(hub, "POST", "/v1/me/passkeys/begin", None, &token).await;
    assert_eq!(refused.status, StatusCode::FORBIDDEN, "{}", refused.body);
    assert_eq!(
        refused.body["error"]["details"]["methods"],
        json!(["apple"])
    );
    let no_passkey = authed(hub, "POST", "/v1/me/step-up/passkey/begin", None, &token).await;
    assert_eq!(no_passkey.code(), "not_found");

    // Another Apple ID earns nothing, even a valid one.
    let other = native_step_up(&setup, &token, "001.someone-else").await;
    assert_eq!(other.code(), "credential_rejected", "{}", other.body);

    let stepped_up = native_step_up(&setup, &token, "001.mine").await;
    assert_eq!(stepped_up.status, StatusCode::OK, "{}", stepped_up.body);
    let grant = stepped_up.body["stepUp"].as_str().unwrap().to_string();
    assert!(stepped_up.body["expiresAt"]
        .as_str()
        .unwrap()
        .ends_with('Z'));
    // No code is exchanged for a step-up: Apple keeps no new grant.
    assert_eq!(setup.fake.calls(|c| c.exchanges.len()), exchanges);
    let begun = hub
        .stepped("POST", "/v1/me/passkeys/begin", None, &token, Some(&grant))
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);

    // A passkey-only account has no Apple step-up.
    let passkey_only = token_of(&passkey_account(hub).await).to_string();
    let none = authed(hub, "POST", STEP_UP, Some(&json!({})), &passkey_only).await;
    assert_eq!(none.status, StatusCode::NOT_FOUND, "{}", none.body);
}

#[sqlx::test(migrations = false)]
async fn an_apple_step_up_belongs_to_its_device_and_its_kind(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let phone = native(&setup, "001.mine", EC_KID, None).await;
    let phone = token_of(&phone.body).to_string();
    let mac = native_on(&setup, "001.mine", EC_KID, None, device("Mac", "macos")).await;
    let mac = token_of(&mac.body).to_string();

    // Begun on the phone, finished from the Mac: refused.
    let begun = authed(hub, "POST", STEP_UP, Some(&json!({})), &phone).await;
    let nonce = begun.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token("001.mine", BUNDLE_ID, Some(&sha256_hex(nonce))),
    });
    let crossed = authed(hub, "POST", STEP_UP_NATIVE, Some(&body), &mac).await;
    assert_eq!(crossed.code(), "ceremony_expired", "{}", crossed.body);

    // A link ceremony does not finish a step-up, nor a step-up ceremony a link.
    let linker = token_of(&passkey_account(hub).await).to_string();
    let begun = stepped(hub, "POST", LINK, Some(&json!({})), &linker).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let nonce = begun.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": begun.body["ceremonyId"],
        "identityToken": setup.fake.token("001.mine", BUNDLE_ID, Some(&sha256_hex(nonce))),
    });
    let crossed = authed(hub, "POST", STEP_UP_NATIVE, Some(&body), &linker).await;
    assert_eq!(crossed.code(), "ceremony_expired", "{}", crossed.body);
    let step = authed(hub, "POST", STEP_UP, Some(&json!({})), &phone).await;
    let nonce = step.body["nonce"].as_str().unwrap();
    let body = json!({
        "ceremonyId": step.body["ceremonyId"],
        "identityToken": setup.fake.token("001.mine", BUNDLE_ID, Some(&sha256_hex(nonce))),
        "authorizationCode": setup.fake.code("001.mine", BUNDLE_ID, None),
    });
    let crossed = authed(hub, "POST", LINK_NATIVE, Some(&body), &phone).await;
    assert_eq!(crossed.code(), "ceremony_expired", "{}", crossed.body);

    // A web step-up's handoff is redeemed only at its own route, by the device that began it.
    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, STEP_UP, Some(&mac), &hash, "b4app").await;
    let target = location(&apple_posts(&setup, &ceremony, &nonce_claim, "001.mine", None).await);
    let handoff = handoff_in(&target, "b4app");
    let body = json!({"handoff": handoff, "verifier": verifier});
    let as_link = authed(hub, "POST", LINK_HANDOFF, Some(&body), &mac).await;
    assert_eq!(as_link.code(), "credential_rejected", "{}", as_link.body);
    let from_phone = authed(hub, "POST", STEP_UP_HANDOFF, Some(&body), &phone).await;
    assert_eq!(
        from_phone.code(),
        "credential_rejected",
        "{}",
        from_phone.body
    );
}

#[sqlx::test(migrations = false)]
async fn a_web_apple_step_up_removes_a_passkey(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let token = token_of(&passkey_account(hub).await).to_string();
    let apple_id = native_link(&setup, &token, "001.both").await;
    let exchanges = setup.fake.calls(|c| c.exchanges.len());
    let me = hub.get("/v1/me", Some(&token)).await;
    let passkey_id = me.body["identities"][0]["id"].as_str().unwrap().to_string();
    assert_ne!(passkey_id, apple_id);

    // Apple's page completed by another Apple ID: the callback redirects with the refusal.
    let (_, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, STEP_UP, Some(&token), &hash, "b4app").await;
    let target =
        location(&apple_posts(&setup, &ceremony, &nonce_claim, "001.stranger", None).await);
    assert_eq!(target, "b4app://auth?error=credential_rejected");

    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, STEP_UP, Some(&token), &hash, "b4app").await;
    let target = location(&apple_posts(&setup, &ceremony, &nonce_claim, "001.both", None).await);
    let handoff = handoff_in(&target, "b4app");
    let body = json!({"handoff": handoff, "verifier": verifier});
    let finished = authed(hub, "POST", STEP_UP_HANDOFF, Some(&body), &token).await;
    assert_eq!(finished.status, StatusCode::OK, "{}", finished.body);
    let grant = finished.body["stepUp"].as_str().unwrap().to_string();
    let again = authed(hub, "POST", STEP_UP_HANDOFF, Some(&body), &token).await;
    assert_eq!(again.code(), "ceremony_expired", "{}", again.body);
    assert_eq!(setup.fake.calls(|c| c.exchanges.len()), exchanges);

    let removed = hub
        .stepped(
            "DELETE",
            &unlink_path(&passkey_id),
            None,
            &token,
            Some(&grant),
        )
        .await;
    assert_eq!(removed.status, StatusCode::NO_CONTENT, "{}", removed.body);
    assert_eq!(kinds(hub, &token).await, ["apple"]);
}

// ---- Configuration and limits ----

#[sqlx::test(migrations = false)]
async fn routes_404_without_apple_config(pool: PgPool) {
    let (_admin, app) = common::migrated(&pool).await;
    let mut config = common::config(Signup::Open);
    config.public_url = Some(Url::parse(PUBLIC_URL).unwrap());
    let hub = Hub::start(app.clone(), config).await;

    let offered = hub.get("/v1/auth/config", None).await;
    assert_eq!(
        offered.body["apple"],
        json!({"native": false, "web": false})
    );

    let mut authenticator = Authenticator::new(ORIGIN);
    let begun = hub.post("/v1/auth/passkey/begin", None).await;
    let attestation = authenticator.register(&begun.body["registration"]);
    let session = hub
        .post(
            "/v1/auth/passkey/finish",
            Some(
                &json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation,
                         "device": device("Mac", "macos")}),
            ),
        )
        .await;
    let token = token_of(&session.body).to_string();

    let answers = [
        hub.post(BEGIN, Some(&json!({}))).await,
        hub.post(NATIVE, Some(&json!({}))).await,
        hub.get(
            &format!("/v1/auth/apple/start?ceremony={}", Uuid::new_v4()),
            None,
        )
        .await,
        hub.post_form(CALLBACK, &[("state", "x")]).await,
        hub.post(HANDOFF, Some(&json!({}))).await,
        authed(&hub, "POST", LINK, Some(&json!({})), &token).await,
        authed(&hub, "POST", LINK_NATIVE, Some(&json!({})), &token).await,
        authed(&hub, "POST", LINK_HANDOFF, Some(&json!({})), &token).await,
        authed(&hub, "POST", STEP_UP, Some(&json!({})), &token).await,
        authed(&hub, "POST", STEP_UP_NATIVE, Some(&json!({})), &token).await,
        authed(&hub, "POST", STEP_UP_HANDOFF, Some(&json!({})), &token).await,
    ];
    for answer in answers {
        assert_eq!(answer.status, StatusCode::NOT_FOUND, "{}", answer.body);
        assert_eq!(answer.code(), "not_found");
    }

    // Apple configured but no public URL: native only.
    let fake = FakeApple::start().await;
    let mut config = apple_config(&fake, Signup::Open);
    config.public_url = None;
    let native_only = Hub::start(app.clone(), config).await;
    let offered = native_only.get("/v1/auth/config", None).await;
    assert_eq!(offered.body["apple"], json!({"native": true, "web": false}));
    let (_, hash) = new_verifier();
    let web = native_only
        .post(
            BEGIN,
            Some(&json!({"verifierHash": hash, "scheme": "b4app"})),
        )
        .await;
    assert_eq!(web.code(), "not_found", "{}", web.body);
    assert_eq!(native_only.post(BEGIN, None).await.status, StatusCode::OK);

    // Without a Services ID: native only too.
    let mut config = apple_config(&fake, Signup::Open);
    let apple = config.apple.as_mut().unwrap();
    apple.services_id = None;
    apple.callback = None;
    let no_services = Hub::start(app.clone(), config).await;
    let offered = no_services.get("/v1/auth/config", None).await;
    assert_eq!(offered.body["apple"], json!({"native": true, "web": false}));

    // Fully configured: both.
    let both = Hub::start(app, apple_config(&fake, Signup::Open)).await;
    let offered = both.get("/v1/auth/config", None).await;
    assert_eq!(offered.body["apple"], json!({"native": true, "web": true}));
}

fn assert_rate_limited(answer: &Answer) {
    assert_eq!(
        answer.status,
        StatusCode::TOO_MANY_REQUESTS,
        "{}",
        answer.body
    );
    assert_eq!(answer.code(), "rate_limited");
}

#[sqlx::test(migrations = false)]
async fn apple_routes_are_rate_limited(pool: PgPool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    for _ in 0..20 {
        assert_eq!(hub.post(BEGIN, None).await.status, StatusCode::OK);
    }
    assert_rate_limited(&hub.post(BEGIN, None).await);
    // `start` counts against the begin limit too.
    assert_rate_limited(
        &hub.get(
            &format!("/v1/auth/apple/start?ceremony={}", Uuid::new_v4()),
            None,
        )
        .await,
    );

    // `native`, `callback`, and `handoff` share the finish limit, counted before the body.
    for _ in 0..4 {
        assert_eq!(
            hub.post(NATIVE, Some(&json!({}))).await.code(),
            "invalid_request"
        );
    }
    for _ in 0..3 {
        hub.post_form(CALLBACK, &[]).await;
    }
    for _ in 0..3 {
        hub.post(HANDOFF, Some(&json!({}))).await;
    }
    assert_rate_limited(&hub.post(NATIVE, Some(&json!({}))).await);
    assert_rate_limited(&hub.post_form(CALLBACK, &[]).await);
    assert_rate_limited(&hub.post(HANDOFF, Some(&json!({}))).await);
}

// ---- Logging ----

#[derive(Clone, Default)]
struct Captured(Arc<Mutex<Vec<u8>>>);

impl Captured {
    fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap()).into_owned()
    }
}

impl std::io::Write for Captured {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for Captured {
    type Writer = Captured;

    fn make_writer(&'a self) -> Captured {
        self.clone()
    }
}

#[sqlx::test(migrations = false)]
async fn no_secret_in_logs(pool: PgPool) {
    use tracing_subscriber::util::SubscriberInitExt;

    // The hub's own subscriber at the most verbose filter, installed as `main` installs it
    // (`init`, which also routes the `log` crate's records, such as reqwest's and rustls's,
    // into it), as the process-wide subscriber.
    let filter = Settings::from_pairs([("B4HUB_LOG", "trace")])
        .log_filter()
        .unwrap();
    let captured = Captured::default();
    b4hub::logging::subscriber(filter, b4hub::cli::LogFormat::Json, captured.clone())
        .try_init()
        .expect("no other test in this binary sets a subscriber");

    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let mut secrets: Vec<String> = Vec::new();

    // Native sign-up and sign-in.
    for _ in 0..2 {
        let (ceremony, nonce) = begin_native(hub).await;
        let token = setup
            .fake
            .token("001.log", BUNDLE_ID, Some(&sha256_hex(&nonce)));
        let code = setup.fake.code("001.log", BUNDLE_ID, None);
        let answer = hub
            .post(
                NATIVE,
                Some(&json!({
                    "ceremonyId": ceremony, "identityToken": token, "authorizationCode": code,
                    "fullName": "Logan Log", "device": device("iPhone", "ios"),
                })),
            )
            .await;
        assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
        secrets.extend([token, code, nonce, token_of(&answer.body).to_string()]);
    }
    let token = secrets.last().unwrap().clone();

    // A web sign-in, with a refused attempt, and a web link.
    let (verifier, hash) = new_verifier();
    let (ceremony, nonce_claim) = begin_web(hub, BEGIN, None, &hash, "b4app").await;
    let id_token = setup.fake.token("001.log", SERVICES_ID, Some(&nonce_claim));
    let code = setup.fake.code("001.log", SERVICES_ID, Some(CALLBACK_URL));
    let target = location(
        &hub.post_form(
            CALLBACK,
            &[
                ("state", &ceremony),
                ("code", &code),
                ("id_token", &id_token),
            ],
        )
        .await,
    );
    let handoff = handoff_in(&target, "b4app");
    assert_eq!(
        redeem(hub, &handoff, &b64(&random::<32>())).await.code(),
        "ceremony_expired"
    );
    let web = redeem(hub, &handoff, &verifier).await;
    assert_eq!(web.status, StatusCode::OK, "{}", web.body);
    secrets.extend([
        verifier.clone(),
        hash,
        id_token,
        code,
        handoff,
        token_of(&web.body).to_string(),
    ]);
    // A passkey account links an Apple ID on the web; the pending handoff is sealed.
    let linker = token_of(&passkey_account(hub).await).to_string();
    secrets.push(linker.clone());
    let (handoff, verifier) = web_link_handoff(&setup, &linker, "001.log2").await;
    let pending: Vec<Vec<u8>> =
        sqlx::query_scalar("SELECT pending FROM auth_handoffs WHERE pending IS NOT NULL")
            .fetch_all(&setup.admin.pool)
            .await
            .unwrap();
    assert_eq!(pending.len(), 2);
    let mut sealed: Vec<Vec<u8>> = pending;
    assert_eq!(
        redeem_link(hub, &linker, &handoff, &verifier).await.status,
        StatusCode::OK
    );
    secrets.extend([verifier, handoff]);

    // A token Apple's checks refuse.
    let (ceremony, nonce) = begin_native(hub).await;
    let refused = setup
        .fake
        .token("001.log", "com.example.other", Some(&sha256_hex(&nonce)));
    hub.post(
        NATIVE,
        Some(&json!({"ceremonyId": ceremony, "identityToken": refused,
                     "authorizationCode": "c.refused", "device": device("iPhone", "ios")})),
    )
    .await;
    secrets.push(refused);

    // The sealed refresh tokens, read before the account that holds one is deleted (revoking
    // it), in every spelling a log line might use.
    sealed.extend(
        stored_refresh(&setup.admin)
            .await
            .into_iter()
            .map(|(_, sealed)| sealed),
    );
    assert_eq!(sealed.len(), 4);
    for bytes in &sealed {
        secrets.extend([
            format!("{bytes:?}"),
            STANDARD.encode(bytes),
            URL_SAFE_NO_PAD.encode(bytes),
            bytes.iter().map(|b| format!("{b:02x}")).collect(),
        ]);
    }
    // The linker unlinks its Apple ID: refused once by Apple, then revoked and removed.
    let me = hub.get("/v1/me", Some(&linker)).await;
    let linked = me.body["identities"]
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["kind"] == "apple")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();
    setup.fake.state.lock().unwrap().fail_revoke = true;
    let failed = stepped(hub, "DELETE", &unlink_path(&linked), None, &linker).await;
    assert_eq!(failed.code(), "internal_error", "{}", failed.body);
    setup.fake.state.lock().unwrap().fail_revoke = false;
    setup.fake.state.lock().unwrap().calls.revoked.clear();
    let unlinked = stepped(hub, "DELETE", &unlink_path(&linked), None, &linker).await;
    assert_eq!(unlinked.status, StatusCode::NO_CONTENT, "{}", unlinked.body);

    let deleted = stepped(hub, "DELETE", "/v1/me", None, &token).await;
    assert_eq!(deleted.status, StatusCode::NO_CONTENT, "{}", deleted.body);
    assert_eq!(setup.fake.calls(|c| c.revoked.len()), 2);
    secrets.extend(setup.fake.calls(|c| c.refresh_tokens.clone()));
    secrets.extend(setup.fake.calls(|c| c.client_secrets.clone()));
    assert!(setup.fake.calls(|c| c.client_secrets.len()) >= 5);

    let text = captured.text();
    for line in [
        "signed up with Apple",
        "signed in with Apple",
        "redeemed a handoff",
        "linked an Apple ID",
        "Apple verification failed",
        "removing a sign-in method failed",
        "removed a sign-in method",
        "deleted an account",
    ] {
        assert!(text.contains(line), "{line} is not logged:\n{text}");
    }
    for secret in &secrets {
        assert!(
            !text.contains(secret.as_str()),
            "{secret} is in the log:\n{text}"
        );
    }
    assert!(
        !text.contains("001.log"),
        "an Apple ID is in the log:\n{text}"
    );
}

#[sqlx::test(migrations = false)]
async fn apple_only_phone_removes_one_mac(pool: PgPool) {
    check_apple_only_removal(pool, false).await;
}

#[sqlx::test(migrations = false)]
async fn apple_only_mac_removes_one_phone(pool: PgPool) {
    check_apple_only_removal(pool, true).await;
}

async fn check_apple_only_removal(pool: PgPool, web: bool) {
    let setup = setup(&pool, Signup::Open).await;
    let hub = &setup.hub;
    let sub = "001.recovery";
    let (from, to) = if web {
        ("macos", "ios")
    } else {
        ("ios", "macos")
    };
    let actor = native_on(&setup, sub, EC_KID, None, device("Current", from)).await;
    let other = native_on(&setup, sub, EC_KID, None, device("Other", to)).await;
    let sibling = native_on(&setup, sub, EC_KID, None, device("Other", to)).await;
    let caller = token_of(&actor.body);
    assert_eq!(kinds(hub, caller).await, ["apple"]);
    let rows = hub.get("/v1/devices", Some(caller)).await.body;
    let target = rows["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == other.body["deviceId"])
        .unwrap();
    let body = json!({"deviceId":target["id"],"revision":target["revision"]});
    let route = "/v1/devices/revoke";
    let denied = hub.stepped("POST", route, Some(&body), caller, None).await;
    assert_eq!(denied.code(), "step_up_required");
    assert_eq!(denied.body["error"]["details"]["methods"], json!(["apple"]));
    let proof = if web {
        let (verifier, hash) = new_verifier();
        let (ceremony, nonce) = begin_web(hub, STEP_UP, Some(caller), &hash, "b4app").await;
        let location = location(&apple_posts(&setup, &ceremony, &nonce, sub, None).await);
        let exchange = json!({"handoff":handoff_in(&location,"b4app"),"verifier":verifier});
        authed(hub, "POST", STEP_UP_HANDOFF, Some(&exchange), caller).await
    } else {
        native_step_up(&setup, caller, sub).await
    };
    assert_eq!(proof.status, StatusCode::OK);
    let grant = proof.body["stepUp"].as_str().unwrap();
    let removed = hub
        .stepped("POST", route, Some(&body), caller, Some(grant))
        .await;
    assert_eq!(removed.status, StatusCode::NO_CONTENT);
    assert_eq!(
        hub.stepped("POST", route, Some(&body), caller, Some(grant))
            .await
            .code(),
        "step_up_required"
    );
    assert_eq!(
        hub.get("/v1/me", Some(token_of(&other.body))).await.status,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        hub.get("/v1/me", Some(token_of(&sibling.body)))
            .await
            .status,
        StatusCode::OK
    );
    assert_eq!(kinds(hub, caller).await, ["apple"]);
}
