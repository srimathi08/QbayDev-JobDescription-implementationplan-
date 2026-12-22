/**
 * @class WhatsAppUtils
 * @desc 
 *   Utility class for integrating with the WhatsApp Business Cloud API (Meta/Facebook).
 *   Handles:
 *   - Sending WhatsApp text messages via HTTP POST
 *   - Downloading media (images or documents) using media ID from webhook payload
 * 
 *   Requires:
 *   - Active Meta configuration in `WhatsApp_Setting__mdt.Default`
 *   - Live credentials (Access Token, App Secret, Verify Token) in `WhatsApp_Credential__c`
 *
 * @author Afrose Ahamed @updated Sathish
 */
public without sharing class WhatsAppUtils {

    public static final String CREDENTIAL_DEFAULT_KEY = 'Default';
    private static final String CREDENTIAL_PROFILE_PREFIX = 'Profile:';
    private static final Integer TOKEN_CHUNK_SIZE = 255;
    private static final Integer TOKEN_CHUNK_COUNT = 8;

    @TestVisible private static WhatsApp_Setting__mdt cachedSetting;
    @TestVisible private static Map<String, WhatsApp_Credential__c> cachedCredentials;
    @TestVisible private static String cachedSiteBaseUrl;

    public static final String DEFAULT_API_VERSION = 'v20.0';

    /** Loads WhatsApp_Setting__mdt.Default via SOQL so LongTextArea fields are never truncated at 255 chars. */
    public static WhatsApp_Setting__mdt getSetting() {
        if (cachedSetting != null) return cachedSetting;
        List<WhatsApp_Setting__mdt> rows = [
            SELECT DeveloperName, MasterLabel, WhatsApp_Enabled__c, Display_Phone_Number__c,
                   Account_Label__c, Active_Profile__c, Meta_App_Id__c, WABA_Id__c, Graph_API_Version__c,
                   Phone_Number_Id__c, Access_Token__c, App_Secret__c, Verify_Token__c,
                   Send_Receipt_Reply__c, Send_Final_Reply__c, Use_Custom_Wording__c,
                   Send_Welcome_Menu__c, Send_Welcome_Image__c,
                   Welcome_Title_Text__c, Welcome_Body_Text__c,
                   Welcome_Logo_Url__c, Welcome_Greeting_Image_Url__c,
                   Receipt_Document_Text__c, Receipt_Message_Text__c,
                   Final_Intro_Text__c, Final_Footer_Text__c, Unauthorized_Text__c
            FROM WhatsApp_Setting__mdt
            WHERE DeveloperName = 'Default'
            LIMIT 1
        ];
        cachedSetting = rows.isEmpty() ? null : rows[0];
        return cachedSetting;
    }

    /** Public HTTPS base URL of the active "Whatsapp" Site, used for webhook, OAuth, and public Static Resource images. */
    public static String resolveWhatsappSiteBaseUrl() {
        if (cachedSiteBaseUrl != null) return String.isBlank(cachedSiteBaseUrl) ? null : cachedSiteBaseUrl;
        String resolved = '';
        try {
            List<Site> sites = [SELECT Id FROM Site WHERE Name = 'Whatsapp' AND Status = 'Active' LIMIT 1];
            if (!sites.isEmpty()) {
                List<SiteDetail> details = [SELECT SecureUrl FROM SiteDetail WHERE DurableId = :sites[0].Id LIMIT 1];
                if (!details.isEmpty() && String.isNotBlank(details[0].SecureUrl)) {
                    resolved = details[0].SecureUrl.removeEnd('/');
                }
            }
        } catch (Exception ignored) {}
        cachedSiteBaseUrl = resolved;
        return String.isBlank(resolved) ? null : resolved;
    }

    /** Returns the public HTTPS URL for a Public Static Resource served via the active Whatsapp Site. */
    public static String resolveStaticResourceUrl(String resourceName) {
        if (String.isBlank(resourceName)) return null;
        String base = resolveWhatsappSiteBaseUrl();
        return String.isBlank(base) ? null : (base + '/resource/' + resourceName.trim());
    }

    public static String resolveAppId() {
        WhatsApp_Setting__mdt s = getSetting();
        return (s != null && String.isNotBlank(s.Meta_App_Id__c)) ? s.Meta_App_Id__c.trim() : null;
    }

    /** Returns the Profile_Key__c used in WhatsApp_Credential__c for a saved Meta profile. */
    public static String profileCredentialKey(String developerName) {
        return String.isBlank(developerName) ? null : CREDENTIAL_PROFILE_PREFIX + developerName.trim();
    }

    /** Generates a deterministic <= 38-char Custom Setting Name for any profile key. */
    private static String buildCredentialName(String profileKey) {
        if (profileKey == CREDENTIAL_DEFAULT_KEY) return CREDENTIAL_DEFAULT_KEY;
        String digest = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(profileKey)));
        return ('P_' + digest).left(38);
    }

    /** Loads all WhatsApp_Credential__c records keyed by Profile_Key__c once per transaction. */
    public static Map<String, WhatsApp_Credential__c> getCredentialsByKey() {
        if (cachedCredentials != null) return cachedCredentials;
        Map<String, WhatsApp_Credential__c> byKey = new Map<String, WhatsApp_Credential__c>();
        for (WhatsApp_Credential__c c : [
            SELECT Id, Name, Profile_Key__c, App_Secret__c, Verify_Token__c,
                   Access_Token_1__c, Access_Token_2__c, Access_Token_3__c, Access_Token_4__c,
                   Access_Token_5__c, Access_Token_6__c, Access_Token_7__c, Access_Token_8__c
            FROM WhatsApp_Credential__c
        ]) {
            String key = String.isNotBlank(c.Profile_Key__c) ? c.Profile_Key__c.trim() : c.Name;
            if (String.isNotBlank(key)) byKey.put(key, c);
        }
        cachedCredentials = byKey;
        return cachedCredentials;
    }

    /** Returns the protected Custom Setting credential row for the given key ('Default' or 'Profile:...'). */
    public static WhatsApp_Credential__c getCredential(String profileKey) {
        if (String.isBlank(profileKey)) return null;
        return getCredentialsByKey().get(profileKey.trim());
    }

    /** Reassembles the chunked Meta Access Token stored across Access_Token_1..8__c. */
    public static String unpackAccessToken(WhatsApp_Credential__c cred) {
        if (cred == null) return null;
        String combined = '';
        for (Integer i = 1; i <= TOKEN_CHUNK_COUNT; i++) {
            String part = (String) cred.get('Access_Token_' + i + '__c');
            if (part != null) combined += part;
        }
        return String.isBlank(combined) ? null : combined.trim();
    }

    /** Splits a Meta Access Token into 255-char Custom Setting chunks. */
    public static void packAccessToken(WhatsApp_Credential__c cred, String rawToken) {
        String clean = String.isBlank(rawToken) ? '' : rawToken.trim();
        Integer len = clean.length();
        for (Integer i = 1; i <= TOKEN_CHUNK_COUNT; i++) {
            Integer startIdx = (i - 1) * TOKEN_CHUNK_SIZE;
            String chunk = null;
            if (startIdx < len) {
                Integer endIdx = Math.min(len, startIdx + TOKEN_CHUNK_SIZE);
                chunk = clean.substring(startIdx, endIdx);
            }
            cred.put('Access_Token_' + i + '__c', chunk);
        }
    }

    /** Upserts protected WhatsApp credentials in WhatsApp_Credential__c and refreshes the transaction cache. */
    public static WhatsApp_Credential__c upsertCredential(String profileKey, String accessToken, String appSecret, String verifyToken) {
        if (String.isBlank(profileKey)) return null;
        String key = profileKey.trim();
        Map<String, WhatsApp_Credential__c> byKey = getCredentialsByKey();
        WhatsApp_Credential__c existing = byKey.get(key);
        WhatsApp_Credential__c cred = existing != null
            ? existing.clone(true, true, false, false)
            : new WhatsApp_Credential__c(Name = buildCredentialName(key), Profile_Key__c = key);
        if (String.isBlank(cred.Name)) cred.Name = buildCredentialName(key);
        cred.Profile_Key__c = key;
        if (!Test.isRunningTest() && key == CREDENTIAL_DEFAULT_KEY && String.isNotBlank(accessToken)) {
            saveMetaAccessTokenToNamedCredential(accessToken);
            packAccessToken(cred, null);
        } else {
            packAccessToken(cred, accessToken);
        }
        cred.App_Secret__c = String.isBlank(appSecret) ? null : appSecret.trim().left(255);
        cred.Verify_Token__c = String.isBlank(verifyToken) ? null : verifyToken.trim().left(255);
        upsert cred;
        byKey.put(key, cred);
        return cred;
    }

    public static void saveMetaAccessTokenToNamedCredential(String accessToken) {
        if (String.isBlank(accessToken) || Test.isRunningTest()) return;
        ConnectApi.CredentialInput credInput = new ConnectApi.CredentialInput();
        credInput.externalCredential = 'Meta_WhatsApp_API';
        credInput.principalName = 'Meta_Principal';
        credInput.principalType = ConnectApi.CredentialPrincipalType.NamedPrincipal;
        credInput.credentials = new Map<String, ConnectApi.CredentialValueInput>();
        ConnectApi.CredentialValueInput val = new ConnectApi.CredentialValueInput();
        val.value = accessToken.trim();
        val.encrypted = true;
        credInput.credentials.put('AccessToken', val);
        try {
            ConnectApi.NamedCredentials.updateCredential(credInput);
        } catch (Exception e) {
            // First-time setup when Meta_Principal has no stored credential yet
            ConnectApi.NamedCredentials.createCredential(credInput);
        }
    }

    public static Boolean hasNamedCredentialToken() {
        return [SELECT COUNT() FROM NamedCredential WHERE DeveloperName = 'Meta_WhatsApp_API'] > 0;
    }

    /** Removes the protected WhatsApp credential row for the given key (for example on disconnect). */
    public static void clearCredential(String profileKey) {
        if (String.isBlank(profileKey)) return;
        String key = profileKey.trim();
        Map<String, WhatsApp_Credential__c> byKey = getCredentialsByKey();
        WhatsApp_Credential__c existing = byKey.remove(key);
        if (existing != null && existing.Id != null) {
            delete existing;
        }
    }

    public static String resolveAppSecret() {
        WhatsApp_Credential__c c = getCredential(CREDENTIAL_DEFAULT_KEY);
        if (c != null && String.isNotBlank(c.App_Secret__c)) return c.App_Secret__c.trim();
        WhatsApp_Setting__mdt s = getSetting();
        return (s != null && String.isNotBlank(s.App_Secret__c)) ? s.App_Secret__c.trim() : null;
    }

    public static String resolveVerifyToken() {
        WhatsApp_Credential__c c = getCredential(CREDENTIAL_DEFAULT_KEY);
        if (c != null && String.isNotBlank(c.Verify_Token__c)) return c.Verify_Token__c.trim();
        WhatsApp_Setting__mdt s = getSetting();
        return (s != null && String.isNotBlank(s.Verify_Token__c)) ? s.Verify_Token__c.trim() : null;
    }

    public static String resolveApiVersion() {
        WhatsApp_Setting__mdt s = getSetting();
        String ver = (s != null && String.isNotBlank(s.Graph_API_Version__c))
            ? s.Graph_API_Version__c.trim()
            : DEFAULT_API_VERSION;
        return ver;
    }

    public static String resolveWabaId() {
        WhatsApp_Setting__mdt s = getSetting();
        return (s != null && String.isNotBlank(s.WABA_Id__c)) ? s.WABA_Id__c.trim() : null;
    }

    public static String resolveAccessToken() {
        String fromCred = unpackAccessToken(getCredential(CREDENTIAL_DEFAULT_KEY));
        if (String.isNotBlank(fromCred)) return fromCred;
        WhatsApp_Setting__mdt s = getSetting();
        return (s != null && String.isNotBlank(s.Access_Token__c)) ? s.Access_Token__c.trim() : null;
    }

    public static String resolveProfileAccessToken(WhatsApp_Meta_Profile__mdt p) {
        if (p == null) return null;
        String fromCred = unpackAccessToken(getCredential(profileCredentialKey(p.DeveloperName)));
        if (String.isNotBlank(fromCred)) return fromCred;
        return String.isNotBlank(p.Access_Token__c) ? p.Access_Token__c.trim() : null;
    }

    public static String resolveProfileAppSecret(WhatsApp_Meta_Profile__mdt p) {
        if (p == null) return null;
        WhatsApp_Credential__c c = getCredential(profileCredentialKey(p.DeveloperName));
        if (c != null && String.isNotBlank(c.App_Secret__c)) return c.App_Secret__c.trim();
        return String.isNotBlank(p.App_Secret__c) ? p.App_Secret__c.trim() : null;
    }

    public static String resolveProfileVerifyToken(WhatsApp_Meta_Profile__mdt p) {
        if (p == null) return null;
        WhatsApp_Credential__c c = getCredential(profileCredentialKey(p.DeveloperName));
        if (c != null && String.isNotBlank(c.Verify_Token__c)) return c.Verify_Token__c.trim();
        return String.isNotBlank(p.Verify_Token__c) ? p.Verify_Token__c.trim() : null;
    }

    public static String resolvePhoneId() {
        WhatsApp_Setting__mdt s = getSetting();
        return (s != null && String.isNotBlank(s.Phone_Number_Id__c)) ? s.Phone_Number_Id__c.trim() : null;
    }

    @future(callout=true)
    public static void sendTextMessage(String messageContent, String toPhone) {
        sendTextMessageSync(messageContent, toPhone);
    }

    /** Sends an optional welcoming WebP sticker (or image) followed by an interactive reply-button card in one async job. */
    @future(callout=true)
    public static void sendWelcomeSequence(
        String greetingImageUrl,
        String logoUrl,
        String bodyText,
        String footerText,
        String buttonsJson,
        String toPhone
    ) {
        if (String.isBlank(toPhone)) return;
        if (String.isNotBlank(greetingImageUrl)) {
            String u = greetingImageUrl.trim();
            Boolean asSticker = u.toLowerCase().contains('sticker') || u.toLowerCase().endsWith('.webp');
            String msgType = asSticker ? 'sticker' : 'image';
            Map<String, Object> greetingRes = postGraphMessage(new Map<String, Object>{
                'messaging_product' => 'whatsapp',
                'recipient_type' => 'individual',
                'to' => toPhone.trim(),
                'type' => msgType,
                msgType => new Map<String, Object>{ 'link' => u }
            }, asSticker ? 'sendWelcomeGreetingSticker' : 'sendWelcomeGreetingImage');
            if (asSticker && greetingRes.get('ok') != true) {
                String fallbackImg = resolveStaticResourceUrl('QuadrobayWelcomeGreeting');
                if (String.isNotBlank(fallbackImg)) {
                    postGraphMessage(new Map<String, Object>{
                        'messaging_product' => 'whatsapp',
                        'recipient_type' => 'individual',
                        'to' => toPhone.trim(),
                        'type' => 'image',
                        'image' => new Map<String, Object>{ 'link' => fallbackImg }
                    }, 'sendWelcomeGreetingFallbackImage');
                }
            }
        }
        sendInteractiveButtonsSync(logoUrl, bodyText, footerText, buttonsJson, toPhone);
    }

    /** Sends a compact interactive reply-button confirmation/prompt asynchronously. */
    @future(callout=true)
    public static void sendInteractivePrompt(String bodyText, String buttonsJson, String toPhone) {
        if (String.isBlank(toPhone) || String.isBlank(bodyText)) return;
        sendInteractiveButtonsSync(null, bodyText, null, buttonsJson, toPhone);
    }

    /** Sends an interactive button message, automatically retrying without image header if Meta rejects an unreachable image URL. */
    public static Map<String, Object> sendInteractiveButtonsSync(
        String headerImageUrl,
        String bodyText,
        String footerText,
        String buttonsJson,
        String toPhone
    ) {
        Map<String, Object> payload = buildInteractiveButtonsPayload(headerImageUrl, bodyText, footerText, buttonsJson, toPhone);
        Map<String, Object> res = postGraphMessage(payload, 'sendInteractiveButtons');
        if (res.get('ok') != true && String.isNotBlank(headerImageUrl)) {
            Map<String, Object> fallbackPayload = buildInteractiveButtonsPayload(null, bodyText, footerText, buttonsJson, toPhone);
            res = postGraphMessage(fallbackPayload, 'sendInteractiveButtonsFallback');
        }
        return res;
    }

    private static Map<String, Object> buildInteractiveButtonsPayload(
        String headerImageUrl,
        String bodyText,
        String footerText,
        String buttonsJson,
        String toPhone
    ) {
        List<Map<String, Object>> buttonEntries = new List<Map<String, Object>>();
        if (String.isNotBlank(buttonsJson)) {
            List<Object> parsed = (List<Object>) JSON.deserializeUntyped(buttonsJson);
            for (Object item : parsed) {
                Map<String, Object> m = (Map<String, Object>) item;
                String bid = m != null ? (String) m.get('id') : null;
                String btitle = m != null ? (String) m.get('title') : null;
                if (String.isNotBlank(bid) && String.isNotBlank(btitle)) {
                    buttonEntries.add(new Map<String, Object>{
                        'type' => 'reply',
                        'reply' => new Map<String, Object>{
                            'id' => bid.left(256),
                            'title' => btitle.left(20)
                        }
                    });
                }
            }
        }

        Map<String, Object> interactive = new Map<String, Object>{
            'type' => 'button',
            'body' => new Map<String, Object>{ 'text' => String.isBlank(bodyText) ? 'Please select an option:' : bodyText.left(1024) },
            'action' => new Map<String, Object>{ 'buttons' => buttonEntries }
        };
        if (String.isNotBlank(headerImageUrl)) {
            interactive.put('header', new Map<String, Object>{
                'type' => 'image',
                'image' => new Map<String, Object>{ 'link' => headerImageUrl.trim() }
            });
        }
        if (String.isNotBlank(footerText)) {
            interactive.put('footer', new Map<String, Object>{ 'text' => footerText.left(60) });
        }

        return new Map<String, Object>{
            'messaging_product' => 'whatsapp',
            'recipient_type' => 'individual',
            'to' => toPhone.trim(),
            'type' => 'interactive',
            'interactive' => interactive
        };
    }

    /** Synchronous WhatsApp text send used both by @future sendTextMessage() and the WhatsApp Configuration test ping. */
    public static Map<String, Object> sendTextMessageSync(String messageContent, String toPhone) {
        Map<String, Object> outcome = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0 };
        if (String.isBlank(messageContent) || String.isBlank(toPhone)) {
            outcome.put('error', 'Recipient phone number and message text are required.');
            return outcome;
        }
        return postGraphMessage(new Map<String, Object>{
            'messaging_product' => 'whatsapp',
            'recipient_type' => 'individual',
            'to' => toPhone.trim(),
            'type' => 'text',
            'text' => new Map<String, Object>{
                'preview_url' => false,
                'body' => messageContent
            }
        }, 'sendTextMessage');
    }

    private static Map<String, Object> postGraphMessage(Map<String, Object> payload, String logMethod) {
        Map<String, Object> outcome = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0 };
        String phoneId = resolvePhoneId();
        String apiVer = resolveApiVersion();

        HttpRequest httpReq = new HttpRequest();
        httpReq.setEndpoint('callout:Meta_WhatsApp_API/' + apiVer + '/' + phoneId + '/messages');
        httpReq.setMethod('POST');
        httpReq.setHeader('Content-Type', 'application/json');
        httpReq.setBody(JSON.serialize(payload));

        Http http = new Http();
        try {
            HttpResponse response = http.send(httpReq);
            Integer code = response.getStatusCode();
            String body = response.getBody();
            outcome.put('statusCode', code);
            outcome.put('body', body);
            System.debug('Whats sent request response: ' + code + ' ' + body);
            if (code >= 200 && code < 300) {
                outcome.put('ok', true);
            } else {
                outcome.put('error', body);
                UtilityClass.createElog(
                    new CalloutException('WhatsApp send failed (' + code + '): ' + body),
                    'WhatsAppUtils',
                    logMethod
                );
            }
        } catch (System.CalloutException ex) {
            outcome.put('error', ex.getMessage());
            System.debug('CalloutException: ' + ex.getMessage());
            UtilityClass.createElog(ex, 'WhatsAppUtils', logMethod);
        } catch (Exception e) {
            outcome.put('error', e.getMessage());
            System.debug('Exception: ' + e.getMessage());
            UtilityClass.createElog(e, 'WhatsAppUtils', logMethod);
        }
        return outcome;
    }

    /** Calls Meta Graph GET /{phoneId} to verify the saved Phone Number ID and Access Token. */
    public static Map<String, Object> verifyConnection() {
        return verifyConnectionWith(null, null, null);
    }

    /** Calls Meta Graph GET /{phoneId} using supplied draft values (falling back to active config when blank). */
    public static Map<String, Object> verifyConnectionWith(String rawPhoneId, String rawToken, String rawApiVersion) {
        return verifyConnectionWith(rawPhoneId, rawToken, rawApiVersion, null);
    }

    public static Map<String, Object> verifyConnectionWith(String rawPhoneId, String rawToken, String rawApiVersion, String rawAppId) {
        Map<String, Object> outcome = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0 };
        String token = String.isNotBlank(rawToken) ? rawToken.trim() : resolveAccessToken();
        String phoneId = String.isNotBlank(rawPhoneId) ? rawPhoneId.trim() : resolvePhoneId();
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();
        String expectedAppId = String.isNotBlank(rawAppId) ? rawAppId.trim() : null;
        outcome.put('phoneId', phoneId);
        outcome.put('apiVersion', apiVer);
        if (expectedAppId != null) outcome.put('expectedAppId', expectedAppId);
        Boolean hasNc = hasNamedCredentialToken();
        if ((String.isBlank(token) && !hasNc) || String.isBlank(phoneId)) {
            outcome.put('error', 'Phone Number ID or Access Token is missing.');
            return outcome;
        }
        HttpRequest req = new HttpRequest();
        String path = '/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(phoneId, 'UTF-8')
            + '?fields=display_phone_number,verified_name,quality_rating';
        if (String.isNotBlank(rawToken)) {
            req.setEndpoint('https://graph.facebook.com' + path);
            req.setHeader('Authorization', 'Bearer ' + rawToken.trim());
        } else {
            req.setEndpoint('callout:Meta_WhatsApp_API' + path);
        }
        req.setMethod('GET');
        try {
            HttpResponse res = new Http().send(req);
            outcome.put('statusCode', res.getStatusCode());
            outcome.put('body', res.getBody());
            if (res.getStatusCode() >= 200 && res.getStatusCode() < 300) {
                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
                if (parsed != null) {
                    outcome.put('displayPhoneNumber', parsed.get('display_phone_number'));
                    outcome.put('verifiedName', parsed.get('verified_name'));
                    outcome.put('qualityRating', parsed.get('quality_rating'));
                }
                if (expectedAppId != null) {
                    String appPath = '/' + EncodingUtil.urlEncode(apiVer, 'UTF-8') + '/app?fields=id,name';
                    HttpRequest appReq = new HttpRequest();
                    if (String.isNotBlank(rawToken)) {
                        appReq.setEndpoint('https://graph.facebook.com' + appPath);
                        appReq.setHeader('Authorization', 'Bearer ' + rawToken.trim());
                    } else {
                        appReq.setEndpoint('callout:Meta_WhatsApp_API' + appPath);
                    }
                    appReq.setMethod('GET');
                    HttpResponse appRes = new Http().send(appReq);
                    if (appRes.getStatusCode() >= 200 && appRes.getStatusCode() < 300) {
                        Map<String, Object> appParsed = (Map<String, Object>) JSON.deserializeUntyped(appRes.getBody());
                        String tokenAppId = appParsed != null && appParsed.get('id') != null ? String.valueOf(appParsed.get('id')).trim() : null;
                        String tokenAppName = appParsed != null && appParsed.get('name') != null ? String.valueOf(appParsed.get('name')).trim() : null;
                        outcome.put('appId', tokenAppId);
                        outcome.put('appName', tokenAppName);
                        if (String.isNotBlank(tokenAppId) && tokenAppId != expectedAppId) {
                            outcome.put('error', 'Meta App ID mismatch: this Access Token belongs to App ID ' + tokenAppId
                                + (String.isNotBlank(tokenAppName) ? ' (' + tokenAppName + ')' : '')
                                + ', not ' + expectedAppId + '.');
                            return outcome;
                        }
                    } else {
                        outcome.put('statusCode', appRes.getStatusCode());
                        outcome.put('error', 'Could not verify Meta App ID ' + expectedAppId + ': ' + appRes.getBody());
                        return outcome;
                    }
                }
                outcome.put('ok', true);
            } else {
                outcome.put('error', res.getBody());
            }
        } catch (Exception e) {
            outcome.put('error', e.getMessage());
        }
        return outcome;
    }

    /**
     * Queries Meta Graph GET /{wabaId}?fields=id,name,phone_numbers{...} to fetch WABA name
     * and all Phone Number IDs registered under that Facebook / Meta Business Account.
     */
    public static Map<String, Object> fetchWabaDetails(String rawWabaId, String rawToken, String rawApiVersion) {
        Map<String, Object> outcome = new Map<String, Object>{
            'ok' => false,
            'statusCode' => 0,
            'phoneNumbers' => new List<Map<String, Object>>()
        };
        String wabaId = String.isNotBlank(rawWabaId) ? rawWabaId.trim() : resolveWabaId();
        String token = String.isNotBlank(rawToken) ? rawToken.trim() : resolveAccessToken();
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();
        outcome.put('wabaId', wabaId);
        outcome.put('apiVersion', apiVer);
        Boolean hasNc = hasNamedCredentialToken();
        if (String.isBlank(wabaId) || (String.isBlank(token) && !hasNc)) {
            outcome.put('error', 'WABA ID and Access Token are required to load numbers from Meta.');
            return outcome;
        }
        HttpRequest req = new HttpRequest();
        String path = '/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(wabaId, 'UTF-8')
            + '?fields=id,name,phone_numbers%7Bid,display_phone_number,verified_name,quality_rating%7D';
        if (String.isNotBlank(rawToken)) {
            req.setEndpoint('https://graph.facebook.com' + path);
            req.setHeader('Authorization', 'Bearer ' + rawToken.trim());
        } else {
            req.setEndpoint('callout:Meta_WhatsApp_API' + path);
        }
        req.setMethod('GET');
        try {
            HttpResponse res = new Http().send(req);
            outcome.put('statusCode', res.getStatusCode());
            outcome.put('body', res.getBody());
            if (res.getStatusCode() >= 200 && res.getStatusCode() < 300) {
                outcome.put('ok', true);
                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
                if (parsed != null) {
                    outcome.put('wabaName', parsed.get('name'));
                    Map<String, Object> phonesWrap = (Map<String, Object>) parsed.get('phone_numbers');
                    List<Object> rawList = phonesWrap != null ? (List<Object>) phonesWrap.get('data') : null;
                    List<Map<String, Object>> cleaned = new List<Map<String, Object>>();
                    if (rawList != null) {
                        for (Object item : rawList) {
                            Map<String, Object> p = (Map<String, Object>) item;
                            cleaned.add(new Map<String, Object>{
                                'id' => p.get('id'),
                                'displayPhoneNumber' => p.get('display_phone_number'),
                                'verifiedName' => p.get('verified_name'),
                                'qualityRating' => p.get('quality_rating')
                            });
                        }
                    }
                    outcome.put('phoneNumbers', cleaned);
                }
            } else {
                outcome.put('error', res.getBody());
            }
        } catch (Exception e) {
            outcome.put('error', e.getMessage());
        }
        return outcome;
    }

    /** Inspects token validity, type, expiry, app ID, and granted permissions via Meta /debug_token. */
    public static Map<String, Object> inspectMetaToken(String rawToken, String rawAppId, String rawAppSecret, String rawApiVersion) {
        String token = String.isNotBlank(rawToken) ? rawToken.trim() : resolveAccessToken();
        String appId = String.isNotBlank(rawAppId) ? rawAppId.trim() : resolveAppId();
        String secret = String.isNotBlank(rawAppSecret) ? rawAppSecret.trim() : resolveAppSecret();
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();

        Map<String, Object> out = new Map<String, Object>{
            'ok' => false,
            'statusCode' => 0,
            'apiVersion' => apiVer,
            'scopes' => new List<String>()
        };
        if (String.isBlank(token)) {
            out.put('error', 'Access Token is missing.');
            return out;
        }
        String inspectorToken = (String.isNotBlank(appId) && String.isNotBlank(secret))
            ? (appId + '|' + secret)
            : token;
        String url = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/debug_token?input_token=' + EncodingUtil.urlEncode(token, 'UTF-8')
            + '&access_token=' + EncodingUtil.urlEncode(inspectorToken, 'UTF-8');

        Map<String, Object> raw = sendGraphCall('GET', url, null, null, null);
        out.put('statusCode', raw.get('statusCode'));
        String hdrVer = validGraphVersion((String) raw.get('apiVersionHeader'));
        if (hdrVer != null) out.put('apiVersion', hdrVer);
        if (raw.get('ok') != true) {
            out.put('error', raw.get('error'));
            return out;
        }
        Map<String, Object> parsed = (Map<String, Object>) raw.get('json');
        Map<String, Object> data = parsed != null ? (Map<String, Object>) parsed.get('data') : null;
        if (data == null) {
            out.put('error', 'Meta /debug_token returned no data.');
            return out;
        }
        out.put('ok', true);
        out.put('isValid', data.get('is_valid') == true);
        out.put('tokenType', data.get('type'));
        out.put('appId', data.get('app_id'));
        out.put('application', data.get('application'));
        Long exp = data.get('expires_at') != null ? Long.valueOf(String.valueOf(data.get('expires_at'))) : 0L;
        out.put('expiresAtEpoch', exp);
        out.put('isPermanent', exp == 0L);
        out.put('expiresLabel', exp == 0L ? 'Never (Permanent token)' : Datetime.newInstance(exp * 1000L).format('dd MMM yyyy HH:mm'));

        List<String> scopeList = new List<String>();
        if (data.get('scopes') instanceof List<Object>) {
            for (Object sc : (List<Object>) data.get('scopes')) scopeList.add(String.valueOf(sc));
        }
        out.put('scopes', scopeList);
        Set<String> scopeSet = new Set<String>(scopeList);
        out.put('hasMessagingScope', scopeSet.contains('whatsapp_business_messaging'));
        out.put('hasManagementScope', scopeSet.contains('whatsapp_business_management'));
        return out;
    }

    /** Discovers accessible Meta Business Portfolios, WABAs, and Phone Numbers for a token. */
    public static Map<String, Object> discoverMetaAssets(String rawToken, String rawApiVersion) {
        String token = String.isNotBlank(rawToken) ? rawToken.trim() : resolveAccessToken();
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();
        Map<String, Object> out = new Map<String, Object>{
            'ok' => false,
            'statusCode' => 0,
            'apiVersion' => apiVer,
            'businesses' => new List<Map<String, Object>>(),
            'wabas' => new List<Map<String, Object>>()
        };
        if (String.isBlank(token)) {
            out.put('error', 'Access Token is required to load Business & WABA accounts.');
            return out;
        }
        String bizUrl = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/me/businesses?fields=id,name';
        Map<String, Object> bizRes = sendGraphCall('GET', bizUrl, token, null, null);
        out.put('statusCode', bizRes.get('statusCode'));
        String bizVer = validGraphVersion((String) bizRes.get('apiVersionHeader'));
        if (bizVer != null) out.put('apiVersion', bizVer);

        List<Map<String, Object>> businesses = new List<Map<String, Object>>();
        List<Map<String, Object>> wabas = new List<Map<String, Object>>();
        Set<String> seenWabaIds = new Set<String>();

        if (bizRes.get('ok') == true) {
            Map<String, Object> parsed = (Map<String, Object>) bizRes.get('json');
            List<Object> bizData = parsed != null ? (List<Object>) parsed.get('data') : null;
            if (bizData != null) {
                Integer limitBiz = Math.min(bizData.size(), 10);
                for (Integer i = 0; i < limitBiz; i++) {
                    Map<String, Object> b = (Map<String, Object>) bizData[i];
                    String bId = String.valueOf(b.get('id'));
                    String bName = String.valueOf(b.get('name'));
                    businesses.add(new Map<String, Object>{ 'id' => bId, 'name' => bName });

                    for (String edge : new List<String>{ 'owned_whatsapp_business_accounts', 'client_whatsapp_business_accounts' }) {
                        String wabaUrl = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
                            + '/' + EncodingUtil.urlEncode(bId, 'UTF-8')
                            + '/' + edge + '?fields=id,name,phone_numbers%7Bid,display_phone_number,verified_name,quality_rating%7D';
                        Map<String, Object> wRes = sendGraphCall('GET', wabaUrl, token, null, null);
                        if (wRes.get('ok') != true) continue;
                        Map<String, Object> wp = (Map<String, Object>) wRes.get('json');
                        List<Object> wList = wp != null ? (List<Object>) wp.get('data') : null;
                        if (wList == null) continue;
                        for (Object wo : wList) {
                            Map<String, Object> wm = (Map<String, Object>) wo;
                            String wId = String.valueOf(wm.get('id'));
                            if (seenWabaIds.contains(wId)) continue;
                            seenWabaIds.add(wId);
                            List<Map<String, Object>> pClean = parsePhoneList((Map<String, Object>) wm.get('phone_numbers'));
                            wabas.add(new Map<String, Object>{
                                'id' => wm.get('id'),
                                'name' => wm.get('name'),
                                'businessId' => bId,
                                'businessName' => bName,
                                'phoneNumbers' => pClean
                            });
                        }
                    }
                }
            }
            out.put('ok', true);
        } else {
            // System User / sandbox tokens often lack /me/businesses; fallback to configured WABA ID if available
            String savedWaba = resolveWabaId();
            if (String.isNotBlank(savedWaba)) {
                Map<String, Object> direct = fetchWabaDetails(savedWaba, token, apiVer);
                if (direct.get('ok') == true) {
                    out.put('ok', true);
                    wabas.add(new Map<String, Object>{
                        'id' => direct.get('wabaId'),
                        'name' => direct.get('wabaName'),
                        'businessName' => 'Configured WABA',
                        'phoneNumbers' => direct.get('phoneNumbers')
                    });
                } else {
                    out.put('error', bizRes.get('error'));
                }
            } else {
                out.put('error', bizRes.get('error'));
            }
        }
        out.put('businesses', businesses);
        out.put('wabas', wabas);
        return out;
    }

    /** Checks or subscribes the Meta App to receive WhatsApp webhooks on a specific WABA. */
    public static Map<String, Object> manageWabaSubscription(String rawWabaId, String rawToken, String rawApiVersion, Boolean subscribeNow) {
        String wabaId = String.isNotBlank(rawWabaId) ? rawWabaId.trim() : resolveWabaId();
        String token = String.isNotBlank(rawToken) ? rawToken.trim() : resolveAccessToken();
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();
        Map<String, Object> out = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0, 'apps' => new List<Object>() };
        if (String.isBlank(wabaId) || String.isBlank(token)) {
            out.put('error', 'WABA ID and Access Token are required.');
            return out;
        }
        String url = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(wabaId, 'UTF-8') + '/subscribed_apps';
        Map<String, Object> res = subscribeNow == true
            ? sendGraphCall('POST', url, token, '', 'application/x-www-form-urlencoded')
            : sendGraphCall('GET', url, token, null, null);
        out.put('statusCode', res.get('statusCode'));
        out.put('ok', res.get('ok') == true);
        if (res.get('ok') == true) {
            Map<String, Object> parsed = (Map<String, Object>) res.get('json');
            if (parsed != null && parsed.get('data') instanceof List<Object>) {
                out.put('apps', (List<Object>) parsed.get('data'));
            }
            out.put('subscribedSuccess', parsed != null && parsed.get('success') == true);
        } else {
            out.put('error', res.get('error'));
        }
        return out;
    }

    /** Registers/updates the Meta App's Webhook Callback URL, Verify Token, and messages field directly from Salesforce. */
    public static Map<String, Object> registerMetaWebhook(String rawAppId, String rawAppSecret, String callbackUrl, String verifyToken, String rawApiVersion) {
        String appId = String.isNotBlank(rawAppId) ? rawAppId.trim() : resolveAppId();
        String secret = String.isNotBlank(rawAppSecret) ? rawAppSecret.trim() : resolveAppSecret();
        String vTok = String.isNotBlank(verifyToken) ? verifyToken.trim() : resolveVerifyToken();
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();
        Map<String, Object> out = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0 };

        if (String.isBlank(appId) || String.isBlank(secret) || String.isBlank(callbackUrl) || String.isBlank(vTok)) {
            out.put('error', 'Meta App ID, App Secret, Callback URL, and Verify Token are all required.');
            return out;
        }
        String url = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(appId, 'UTF-8') + '/subscriptions';
        String body = 'object=whatsapp_business_account'
            + '&callback_url=' + EncodingUtil.urlEncode(callbackUrl.trim(), 'UTF-8')
            + '&verify_token=' + EncodingUtil.urlEncode(vTok, 'UTF-8')
            + '&fields=messages'
            + '&include_values=true'
            + '&access_token=' + EncodingUtil.urlEncode(appId + '|' + secret, 'UTF-8');

        Map<String, Object> res = sendGraphCall('POST', url, null, body, 'application/x-www-form-urlencoded');
        out.put('statusCode', res.get('statusCode'));
        out.put('ok', res.get('ok') == true);
        if (res.get('ok') != true) out.put('error', res.get('error'));
        return out;
    }

    /** Exchanges a Facebook OAuth authorization code for a long-lived access token. */
    public static Map<String, Object> exchangeOAuthCode(String appId, String appSecret, String redirectUri, String code, String rawApiVersion) {
        String apiVer = String.isNotBlank(rawApiVersion) ? rawApiVersion.trim() : resolveApiVersion();
        Map<String, Object> out = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0 };
        if (String.isBlank(appId) || String.isBlank(appSecret) || String.isBlank(redirectUri) || String.isBlank(code)) {
            out.put('error', 'Meta App ID, App Secret, Redirect URI, and authorization code are required.');
            return out;
        }
        String tokenUrl = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/oauth/access_token?client_id=' + EncodingUtil.urlEncode(appId.trim(), 'UTF-8')
            + '&redirect_uri=' + EncodingUtil.urlEncode(redirectUri.trim(), 'UTF-8')
            + '&client_secret=' + EncodingUtil.urlEncode(appSecret.trim(), 'UTF-8')
            + '&code=' + EncodingUtil.urlEncode(code.trim(), 'UTF-8');

        Map<String, Object> shortRes = sendGraphCall('GET', tokenUrl, null, null, null);
        out.put('statusCode', shortRes.get('statusCode'));
        String shortHdrVer = validGraphVersion((String) shortRes.get('apiVersionHeader'));
        out.put('apiVersion', shortHdrVer != null ? shortHdrVer : apiVer);
        if (shortRes.get('ok') != true) {
            out.put('error', shortRes.get('error'));
            return out;
        }
        Map<String, Object> parsed = (Map<String, Object>) shortRes.get('json');
        String shortTok = parsed != null ? (String) parsed.get('access_token') : null;
        if (String.isBlank(shortTok)) {
            out.put('error', 'Meta did not return an access_token.');
            return out;
        }
        // Best-effort upgrade to 60-day long-lived user token
        String longUrl = 'https://graph.facebook.com/' + EncodingUtil.urlEncode(apiVer, 'UTF-8')
            + '/oauth/access_token?grant_type=fb_exchange_token'
            + '&client_id=' + EncodingUtil.urlEncode(appId.trim(), 'UTF-8')
            + '&client_secret=' + EncodingUtil.urlEncode(appSecret.trim(), 'UTF-8')
            + '&fb_exchange_token=' + EncodingUtil.urlEncode(shortTok, 'UTF-8');
        Map<String, Object> longRes = sendGraphCall('GET', longUrl, null, null, null);
        String longHdrVer = validGraphVersion((String) longRes.get('apiVersionHeader'));
        if (longHdrVer != null) out.put('apiVersion', longHdrVer);
        if (longRes.get('ok') == true) {
            Map<String, Object> lp = (Map<String, Object>) longRes.get('json');
            String longTok = lp != null ? (String) lp.get('access_token') : null;
            if (String.isNotBlank(longTok)) {
                out.put('ok', true);
                out.put('accessToken', longTok);
                out.put('isLongLived', true);
                return out;
            }
        }
        out.put('ok', true);
        out.put('accessToken', shortTok);
        out.put('isLongLived', false);
        return out;
    }

    public static String validGraphVersion(String raw) {
        if (String.isBlank(raw)) return null;
        String t = raw.trim();
        return Pattern.matches('^v[0-9]{1,2}\\.[0-9]$', t) ? t : null;
    }

    private static List<Map<String, Object>> parsePhoneList(Map<String, Object> phonesWrap) {
        List<Map<String, Object>> cleaned = new List<Map<String, Object>>();
        List<Object> rawList = phonesWrap != null ? (List<Object>) phonesWrap.get('data') : null;
        if (rawList != null) {
            for (Object item : rawList) {
                Map<String, Object> p = (Map<String, Object>) item;
                cleaned.add(new Map<String, Object>{
                    'id' => p.get('id'),
                    'displayPhoneNumber' => p.get('display_phone_number'),
                    'verifiedName' => p.get('verified_name'),
                    'qualityRating' => p.get('quality_rating')
                });
            }
        }
        return cleaned;
    }

    private static Map<String, Object> sendGraphCall(String method, String url, String bearerToken, String body, String contentType) {
        Map<String, Object> out = new Map<String, Object>{ 'ok' => false, 'statusCode' => 0 };
        HttpRequest req = new HttpRequest();
        req.setEndpoint(url);
        req.setMethod(method);
        if (String.isNotBlank(bearerToken)) req.setHeader('Authorization', 'Bearer ' + bearerToken);
        if (String.isNotBlank(contentType)) req.setHeader('Content-Type', contentType);
        if (body != null) req.setBody(body);
        try {
            HttpResponse res = new Http().send(req);
            out.put('statusCode', res.getStatusCode());
            out.put('body', res.getBody());
            String apiVerHdr = res.getHeader('facebook-api-version');
            if (String.isNotBlank(apiVerHdr)) out.put('apiVersionHeader', apiVerHdr.trim());
            if (res.getStatusCode() >= 200 && res.getStatusCode() < 300) {
                out.put('ok', true);
                if (String.isNotBlank(res.getBody())) {
                    Object parsed = JSON.deserializeUntyped(res.getBody());
                    if (parsed instanceof Map<String, Object>) out.put('json', parsed);
                }
            } else {
                out.put('error', res.getBody());
            }
        } catch (Exception e) {
            out.put('error', e.getMessage());
        }
        return out;
    }
    
    public class MediaInfo {
        public String url;
        public Long fileSize;
        public String mimeType;
    }

    public static MediaInfo fetchMediaInfo(String mediaId) {
        if (String.isBlank(mediaId)) {
            throw new CalloutException('WhatsApp mediaId is missing.');
        }
        String apiVer = resolveApiVersion();

        Http httpObj = new Http();
        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:Meta_WhatsApp_API/' + apiVer + '/' + mediaId);
        request.setMethod('GET');
        HttpResponse response = httpObj.send(request);
        System.debug(response.getBody());

        if (response.getStatusCode() < 200 || response.getStatusCode() >= 300) {
            throw new CalloutException('Failed to fetch WhatsApp media metadata (' + response.getStatusCode() + '): ' + response.getBody());
        }

        Map<String, Object> result = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
        MediaInfo info = new MediaInfo();
        info.url = result != null ? (String) result.get('url') : null;
        info.mimeType = result != null ? (String) result.get('mime_type') : null;
        Object rawSize = result != null ? result.get('file_size') : null;
        if (rawSize != null) {
            try {
                info.fileSize = Long.valueOf(String.valueOf(rawSize));
            } catch (Exception e) {
                info.fileSize = null;
            }
        }
        if (String.isBlank(info.url)) {
            throw new CalloutException('WhatsApp media metadata missing download url: ' + response.getBody());
        }
        return info;
    }

    public static Blob downloadMediaUrl(String downloadUrl) {
        if (String.isBlank(downloadUrl)) {
            throw new CalloutException('WhatsApp media download url is missing.');
        }
        Http http = new Http();
        HttpRequest requestmedia = new HttpRequest();
        if (downloadUrl.startsWithIgnoreCase('https://lookaside.fbsbx.com')) {
            requestmedia.setEndpoint('callout:Meta_WhatsApp_Media' + downloadUrl.substring('https://lookaside.fbsbx.com'.length()));
        } else {
            requestmedia.setEndpoint(downloadUrl);
        }
        requestmedia.setMethod('GET');
        HttpResponse responsemedia = http.send(requestmedia);
        System.debug('Download Image Response: ' + responsemedia);
        if (responsemedia.getStatusCode() < 200 || responsemedia.getStatusCode() >= 300) {
            throw new CalloutException('Failed to download WhatsApp media (' + responsemedia.getStatusCode() + '): ' + responsemedia.getBody());
        }
        return responsemedia.getBodyAsBlob();
    }

    public static Blob getMedia(String mediaId){
        System.debug('mediaid: ' + mediaId);
        MediaInfo info = fetchMediaInfo(mediaId);
        return downloadMediaUrl(info.url);
    } 
}