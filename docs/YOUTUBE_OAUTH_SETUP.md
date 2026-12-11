# Konfiguracja YouTube Live API (Webowy OAuth 2.0 + PKCE dla Androida) — Bez sekretów w Git

Niniejszy przewodnik opisuje bezpieczną konfigurację integracji **VolleyLive** z **YouTube Live Streaming API (YouTube Data API v3)** w modelu **OAuth 2.0 + PKCE przez Chrome Custom Tabs (`flutter_appauth`)** — zgodnym ze standardem RFC 8252 i przepływem SportCam.

## Dlaczego to rozwiązanie jest bezpieczne?

1. **Zero `client_secret` w aplikacji, APK i repozytorium GitHub** (RFC 8252: *OAuth 2.0 for Native Apps* z wymuszonym **PKCE S256**).
2. **Brak osadzonego WebView**: logowanie odbywa się wyłącznie w systemowej przeglądarce (**Chrome Custom Tabs**), dzięki czemu aplikacja nigdy nie widzi hasła użytkownika, a Google umożliwia wybór **kanału marki (YouTube Brand Account)**.
3. **Zero sekretów i Client ID w plikach Git/Android**:
   - W `android/app/build.gradle.kts` znajduje się wyłącznie publiczna nazwa pakietu `com.goshawk.volleylive.volleylive` jako `appAuthRedirectScheme`.
   - Publiczny `GOOGLE_ANDROID_CLIENT_ID` przekazywany jest wyłącznie z lokalnego, ignorowanego przez Git pliku `config/oauth.local.json` (`--dart-define-from-file`).
4. **Szyfrowane przechowywanie i transport**:
   - `refresh_token` szyfrowany wyłącznie w **Android Keystore** (`SecureStorageService`); `access_token` wyłącznie w pamięci RAM.
   - Jednorazowy klucz strumienia (`isReusable: false`) trafia wyłącznie do Android Keystore i jest automatycznie kasowany po zakończeniu transmisji (Krok 7).
   - Transport wideo wymusza szyfrowany **RTMPS (TLS)** bez cichego downgrade'u do `rtmp://`, a `network_security_config.xml` wymusza HTTPS dla wszystkich domen Google i YouTube.
   - Odłączenie konta wywołuje oficjalny endpoint unieważniania tokenów `POST https://oauth2.googleapis.com/revoke`.

---

## Krok 1: Projekt Google Cloud i włączenie YouTube Data API v3

1. Otwórz [Google Cloud Console](https://console.cloud.google.com/).
2. Utwórz nowy projekt (np. `VolleyLive-Android`) lub wybierz istniejący.
3. Przejdź do **APIs & Services → Library**, wyszukaj **YouTube Data API v3** i kliknij **Enable**.

---

## Krok 2: Ekran zgody OAuth (Google Auth Platform / OAuth Consent Screen)

1. Przejdź do **Google Auth Platform → Branding / Audience** (lub **APIs & Services → OAuth consent screen**).
2. Wybierz typ odbiorców: **External** (dla kont prywatnych Gmail oraz kont marki YouTube).
3. Wypełnij nazwę aplikacji (`VolleyLive`) oraz adresy kontaktowe.
4. W sekcji **Data Access (Scopes)** dodaj minimalny wymagany zakres:
   - `https://www.googleapis.com/auth/youtube.force-ssl`
5. W sekcji **Audience → Test users** dodaj adresy Gmail osób, które będą testować tworzenie transmisji (w trybie *Testing* do 100 kont; przed publikacją w Google Play wymagane jest *OAuth App Verification*).
6. Upewnij się, że na docelowym kanale YouTube transmisje na żywo są aktywne (YouTube Studio → Transmisja na żywo; dla nowego kanału aktywacja trwa 24 godziny).

---

## Krok 3: Pobranie odcisku SHA-1 certyfikatu podpisującego Android

### Klucz debugowy (testy lokalne)
```powershell
keytool -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android
```
Skopiuj wartość linii `SHA1:`.

### Klucz release (produkcja / Google Play)
```powershell
keytool -list -v -keystore sciezka\do\release.jks -alias twoj_alias
```

---

## Krok 4: Utworzenie klienta OAuth 2.0 typu Android (jedyny potrzebny klient!)

1. Przejdź do **APIs & Services → Credentials → Create Credentials → OAuth client ID**.
2. Wybierz:
   - **Application type:** `Android`
   - **Name:** `VolleyLive Android`
   - **Package name:** `com.goshawk.volleylive.volleylive`
   - **SHA-1 certificate fingerprint:** wklej SHA-1 z Kroku 3.
3. Po utworzeniu otwórz tego klienta, rozwiń **Advanced Settings** i zaznacz:
   - **Enable custom URI scheme** → kliknij **Save**.
   *(Niezbędne dla powrotu z Chrome Custom Tabs na `com.goshawk.volleylive.volleylive:/oauth2redirect`).*
4. Skopiuj **Client ID** (kończący się na `.apps.googleusercontent.com`).
   - *Uwaga:* Klient typu Android **nie posiada** `client_secret`. Nie twórz ani nie pobieraj żadnych plików `client_secret*.json`.

---

## Krok 5: Lokalna konfiguracja budowania (poza Git)

1. Skopiuj szablon `config/oauth.example.json` do `config/oauth.local.json`:
   ```json
   {
     "GOOGLE_ANDROID_CLIENT_ID": "TWOJ-ANDROID-CLIENT-ID.apps.googleusercontent.com"
   }
   ```
2. Zweryfikuj przez `git status`, że `config/oauth.local.json` **nie jest śledzony przez Git**.
3. Uruchamiaj i buduj aplikację:
   ```powershell
   flutter run --dart-define-from-file=config/oauth.local.json
   ```
   lub release:
   ```powershell
   flutter build apk --release --dart-define-from-file=config/oauth.local.json
   ```

---

## Przepływ użytkownika w aplikacji (7 kroków)

1. Kliknij **START LIVE** na ekranie kamery/scorera.
2. Wybierz zakładkę **YouTube Live**.
3. Kliknij **Zaloguj na YouTube (przeglądarka)** — zaloguj się w Chrome Custom Tabs i wybierz docelowy kanał (również Brand Account).
4. Wpisz tytuł / wybierz prywatność i kliknij **Utwórz transmisję na YouTube** — transmisja przechodzi w stan **GOTOWA DO STARTU** (z linkiem `youtu.be/...`).
5. Kliknij **START** — smartfon zaczyna wysyłać obraz RTMPS, a YouTube automatycznie przełącza transmisję na `LIVE`.
6. Kliknij **STOP** — smartfon natychmiast zatrzymuje wysyłanie strumienia, ale transmisja na YouTube pozostaje otwarta (możesz kliknąć **WZNÓW**).
7. Kliknij **ZAKOŃCZ** i potwierdź — aplikacja finalizuje transmisję na YouTube (`complete`), zapisuje ją jako VOD i kasuje jednorazowy klucz z Android Keystore.
