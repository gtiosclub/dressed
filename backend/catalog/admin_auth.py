"""Separate operator accounts and revocable sessions; never Firebase app users."""
import hashlib
import hmac
import json
import secrets
import time
from http.cookies import SimpleCookie, CookieError

COOKIE = 'dressed_admin_session'


def password_record(password, salt=None):
    if not isinstance(password, str) or not 8 <= len(password) <= 256:
        raise ValueError('password must contain 8–256 characters')
    salt = salt or secrets.token_hex(16)
    digest = hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt), n=16384, r=8, p=1).hex()
    return {'salt': salt, 'hash': digest}


class AdminAccounts:
    def __init__(self, store, accounts, origin='', clock=time.time):
        self.store, self.accounts, self.origin, self.clock = store, accounts, origin.rstrip('/'), clock
        for email, record in accounts.items():
            if email != email.strip().lower() or '@' not in email:
                raise ValueError('invalid operator email')
            if len(bytes.fromhex(record['salt'])) != 16 or len(bytes.fromhex(record['hash'])) != 64:
                raise ValueError('invalid operator password record')
        if self.origin and not self.origin.startswith('https://'):
            raise ValueError('hosted admin requires HTTPS')
        with store.db() as db:
            db.executescript('''
                CREATE TABLE IF NOT EXISTS admin_sessions (
                  digest TEXT PRIMARY KEY, email TEXT NOT NULL, csrf TEXT NOT NULL, expires REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS admin_login_attempts (
                  id INTEGER PRIMARY KEY, email TEXT NOT NULL, address TEXT NOT NULL, created REAL NOT NULL);
            ''')

    def same_origin(self, env):
        expected = self.origin or 'http://' + env.get('HTTP_HOST', '127.0.0.1')
        return env.get('HTTP_ORIGIN') == expected

    def cookie(self, value='', max_age=0):
        return f'{COOKIE}={value}; Path=/; HttpOnly; SameSite=Strict; Max-Age={max_age}' + ('; Secure' if self.origin else '')

    def session(self, env):
        try:
            cookie = SimpleCookie(env.get('HTTP_COOKIE', ''))
            value = cookie[COOKIE].value
        except (KeyError, ValueError, CookieError):
            return None
        digest = hashlib.sha256(value.encode()).hexdigest()
        with self.store.db() as db:
            row = db.execute('SELECT * FROM admin_sessions WHERE digest=? AND expires>?', (digest, self.clock())).fetchone()
        return dict(row) if row and row['email'] in self.accounts else None

    def login(self, email, password, address):
        if not isinstance(email, str) or not isinstance(password, str) or len(email) > 254 or len(password) > 256:
            raise ValueError('invalid login')
        email = email.strip().lower()
        with self.store.db() as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('DELETE FROM admin_login_attempts WHERE created<?', (self.clock() - 900,))
            count = db.execute('SELECT count(*) FROM admin_login_attempts WHERE email=? OR address=?', (email, address)).fetchone()[0]
            if count >= 8:
                raise PermissionError('Too many attempts. Try again in 15 minutes.')
            db.execute('INSERT INTO admin_login_attempts(email,address,created) VALUES (?,?,?)', (email, address, self.clock()))
        record = self.accounts.get(email, {'salt': '00' * 16, 'hash': '00' * 64})
        digest = password_record(password if len(password) >= 8 else 'invalid-password', record['salt'])['hash']
        if not hmac.compare_digest(digest, record['hash']) or email not in self.accounts:
            return None
        value, csrf = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        with self.store.db() as db:
            db.execute('DELETE FROM admin_sessions WHERE expires<=?', (self.clock(),))
            db.execute('INSERT INTO admin_sessions VALUES (?,?,?,?)',
                       (hashlib.sha256(value.encode()).hexdigest(), email, csrf, self.clock() + 28800))
            db.execute('DELETE FROM admin_login_attempts WHERE email=?', (email,))
        return {'email': email, 'csrf': csrf, 'cookie': self.cookie(value, 28800)}

    def logout(self, session):
        with self.store.db() as db:
            db.execute('DELETE FROM admin_sessions WHERE digest=?', (session['digest'],))
