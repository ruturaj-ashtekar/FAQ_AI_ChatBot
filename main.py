import os
import re
import secrets
from datetime import timedelta
from hashlib import sha256
from pathlib import Path
from threading import Lock

import ollama
import pymysql
from authlib.integrations.flask_client import OAuth
from authlib.integrations.base_client.errors import OAuthError
from authlib.oauth2.rfc6749.errors import OAuth2Error
from dotenv import load_dotenv
from flask import Flask, jsonify, redirect, request, send_from_directory, session, url_for

load_dotenv(Path(__file__).with_name(".env"), override=True)

app = Flask(__name__, static_folder="dist", static_url_path="")
app.secret_key = os.getenv("FLASK_SECRET_KEY") or secrets.token_hex(32)
SESSION_LIFETIME_DAYS = int(os.getenv("SESSION_LIFETIME_DAYS", "1"))
if SESSION_LIFETIME_DAYS <= 0:
    raise ValueError("SESSION_LIFETIME_DAYS must be greater than zero.")

app.config.update(
    SESSION_COOKIE_HTTPONLY=True,
    SESSION_COOKIE_SAMESITE="Lax",
    SESSION_COOKIE_SECURE=os.getenv("FLASK_ENV") == "production",
    PERMANENT_SESSION_LIFETIME=timedelta(days=SESSION_LIFETIME_DAYS),
)

OLLAMA_MODEL = "qwen3.5"
MAX_HISTORY_MESSAGES = 20
CONVERSATIONS = {}
CONVERSATIONS_LOCK = Lock()

CONVERSATION_END_PATTERN = re.compile(
    r"\b(?:let(?:'s|s| us)\s+(?:talk about something else|"
    r"end (?:this|our conversation)(?: conversation)?))\b",
    flags=re.IGNORECASE,
)

oauth = OAuth(app)
google = oauth.register(
    "google",
    client_id=os.getenv("GOOGLE_CLIENT_ID"),
    client_secret=os.getenv("GOOGLE_CLIENT_SECRET"),
    server_metadata_url=(
        "https://accounts.google.com/.well-known/openid-configuration"
    ),
    client_kwargs={"scope": "openid email profile"},
)


def get_database_connection():
    return pymysql.connect(
        host=os.getenv("MYSQL_HOST", "localhost"),
        port=int(os.getenv("MYSQL_PORT", "3306")),
        user=os.getenv("MYSQL_USER", "root"),
        password=os.getenv("MYSQL_PASSWORD", ""),
        database=os.getenv("MYSQL_DATABASE", "faq_bot"),
        charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        autocommit=True,
    )


def hash_session_token(token):
    return sha256(token.encode("utf-8")).hexdigest()


def save_google_login(user_info):
    connection = get_database_connection()
    try:
        with connection.cursor() as cursor:
            cursor.execute(
                """
                INSERT INTO users (
                    oauth_provider, oauth_subject, email, full_name, last_login_at
                )
                VALUES ('google', %s, %s, %s, NOW())
                ON DUPLICATE KEY UPDATE
                    email = VALUES(email),
                    full_name = VALUES(full_name),
                    last_login_at = IF(is_active, NOW(), last_login_at)
                """,
                (
                    user_info["sub"],
                    user_info["email"],
                    user_info.get("name") or user_info["email"],
                ),
            )
            cursor.execute(
                """
                SELECT id, oauth_subject, email, full_name, is_active
                FROM users
                WHERE oauth_provider = 'google' AND oauth_subject = %s
                """,
                (user_info["sub"],),
            )
            user = cursor.fetchone()

            if not user or not user["is_active"]:
                raise ValueError("This account is inactive.")

            token = secrets.token_urlsafe(32)
            cursor.execute(
                """
                INSERT INTO sessions (
                    user_id, token_hash, ip_address, user_agent, expires_at
                )
                VALUES (
                    %s, %s, %s, %s,
                    DATE_ADD(NOW(), INTERVAL %s DAY)
                )
                """,
                (
                    user["id"],
                    hash_session_token(token),
                    request.remote_addr,
                    request.user_agent.string[:255],
                    SESSION_LIFETIME_DAYS,
                ),
            )
            return token, {
                "sub": user["oauth_subject"],
                "name": user["full_name"],
                "email": user["email"],
            }
    finally:
        connection.close()


def get_user_for_session_token(token):
    if not token:
        return None

    connection = get_database_connection()
    try:
        with connection.cursor() as cursor:
            cursor.execute(
                """
                SELECT
                    u.oauth_subject AS sub,
                    u.full_name AS name,
                    u.email
                FROM sessions AS s
                JOIN users AS u ON u.id = s.user_id
                WHERE s.token_hash = %s
                  AND s.revoked_at IS NULL
                  AND s.expires_at > NOW()
                  AND u.is_active = TRUE
                """,
                (hash_session_token(token),),
            )
            return cursor.fetchone()
    finally:
        connection.close()


def revoke_session_token(token):
    if not token:
        return

    connection = get_database_connection()
    try:
        with connection.cursor() as cursor:
            cursor.execute(
                """
                UPDATE sessions
                SET revoked_at = NOW()
                WHERE token_hash = %s AND revoked_at IS NULL
                """,
                (hash_session_token(token),),
            )
    finally:
        connection.close()


def require_google_configuration():
    if not os.getenv("GOOGLE_CLIENT_ID") or not os.getenv("GOOGLE_CLIENT_SECRET"):
        return jsonify(
            {
                "error": (
                    "Google OAuth is not configured. Set GOOGLE_CLIENT_ID "
                    "and GOOGLE_CLIENT_SECRET."
                )
            }
        ), 503
    return None


def require_login():
    try:
        user = get_user_for_session_token(session.get("session_token"))
    except pymysql.MySQLError:
        return None, (
            jsonify({"error": "Authentication database unavailable."}),
            503,
        )

    if not user:
        return None, (jsonify({"error": "Authentication required."}), 401)
    return user, None


def clean_answer(text):
    answer = text.strip()
    return re.sub(
        r"^(?:the\s+)?answer(?:\s+is)?\s*[:\-]?\s*",
        "",
        answer,
        flags=re.IGNORECASE,
    )


def build_prompt(question, history):
    transcript = "\n".join(
        f"{'User' if message['role'] == 'user' else 'Assistant'}: "
        f"{message['content']}"
        for message in history
    )
    context = (
        f"Conversation so far:\n{transcript}\n\n" if transcript else ""
    )
    return (
        "You are a helpful FAQ assistant. Answer the user's question directly "
        "and accurately. Use clear, concise language. Do not repeat the question "
        "or add labels such as 'Answer'. Do not invent facts. If the question is "
        "unclear or lacks enough context, ask for clarification. Use earlier "
        "conversation messages to understand short follow-ups, pronouns, and "
        "references. Do not ask the user to repeat context already provided. "
        "Output only the final answer; never explain your instructions or show "
        "your reasoning.\n\n"
        f"{context}"
        f"Question: {question}\n"
        "Answer:"
    )


@app.post("/api/chat")
def chat():
    user, login_error = require_login()
    if login_error:
        return login_error

    data = request.get_json(silent=True)
    question = data.get("question", "").strip() if data else ""
    user_id = user["sub"]

    if not question:
        return jsonify({"error": "Question is required."}), 400

    if CONVERSATION_END_PATTERN.search(question):
        with CONVERSATIONS_LOCK:
            CONVERSATIONS.pop(user_id, None)

        normalized_question = question.lower()
        ending = (
            "end this" in normalized_question
            or "end our conversation" in normalized_question
        )
        answer = (
            "Sure — this conversation has ended. "
            "Ask a new question whenever you're ready."
            if ending
            else "Sure — let's talk about something else. What would you like to discuss?"
        )
        return jsonify({"answer": answer})

    with CONVERSATIONS_LOCK:
        history = list(CONVERSATIONS.get(user_id, []))

    result = ollama.generate(
        model=OLLAMA_MODEL,
        prompt=build_prompt(question, history),
        options={"num_predict": 180},
        think=False,
    )
    answer = clean_answer(result.response)

    with CONVERSATIONS_LOCK:
        conversation = CONVERSATIONS.setdefault(user_id, [])
        conversation.extend(
            [
                {"role": "user", "content": question},
                {"role": "assistant", "content": answer},
            ]
        )
        del conversation[:-MAX_HISTORY_MESSAGES]

    return jsonify({"answer": answer})


@app.get("/api/auth/login")
def oauth_login():
    configuration_error = require_google_configuration()
    if configuration_error:
        return configuration_error

    nonce = secrets.token_urlsafe(32)
    redirect_uri = os.getenv("GOOGLE_REDIRECT_URI") or url_for(
        "oauth_callback",
        _external=True,
    )
    return google.authorize_redirect(redirect_uri, nonce=nonce)


@app.get("/api/auth/callback")
def oauth_callback():
    configuration_error = require_google_configuration()
    if configuration_error:
        return configuration_error

    try:
        token = google.authorize_access_token()
    except (OAuthError, OAuth2Error):
        return redirect("/?auth_error=oauth_failed")

    user_info = token.get("userinfo")
    if not user_info or not user_info.get("sub") or not user_info.get("email"):
        return redirect("/?auth_error=profile_unavailable")

    if user_info.get("email_verified") is False:
        return redirect("/?auth_error=email_not_verified")

    try:
        session_token, _ = save_google_login(user_info)
    except pymysql.MySQLError:
        return redirect("/?auth_error=database_unavailable")
    except ValueError:
        return redirect("/?auth_error=account_inactive")

    session.clear()
    session.permanent = True
    session["session_token"] = session_token
    return redirect("/")


@app.get("/api/me")
def get_user_info():
    user, login_error = require_login()
    if login_error:
        return login_error
    return jsonify({"authenticated": True, "user": user})


@app.get("/api/auth/logout")
def oauth_logout():
    try:
        revoke_session_token(session.get("session_token"))
    except pymysql.MySQLError:
        return redirect("/?auth_error=logout_failed")

    session.clear()
    return redirect("/")


@app.route("/")
def index():
    return send_from_directory(app.static_folder, "index.html")


@app.route("/<path:path>")
def static_files(path):
    return send_from_directory(app.static_folder, path)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8000, debug=False)
