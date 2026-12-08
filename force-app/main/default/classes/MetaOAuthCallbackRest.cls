/**
 * Direct public Salesforce Site Apex REST callback for Facebook / Meta OAuth
 * (/services/apexrest/whatsapp/oauth/v1?code=...&state=...).
 * Avoids Lightning <-> Visualforce cross-domain session bounces that can drop OAuth query parameters.
 */
@RestResource(urlMapping='/whatsapp/oauth/v1/*')
global without sharing class MetaOAuthCallbackRest {

    public class CallbackOutcome {
        public Boolean success;
        public String message;
    }

    @HttpGet
    global static void handleCallback() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        res.addHeader('Content-Type', 'text/html; charset=UTF-8');
        res.addHeader('Cache-Control', 'no-store, no-cache, must-revalidate');

        Map<String, String> params = req != null && req.params != null ? req.params : new Map<String, String>();
        String err = params.get('error_description');
        if (String.isBlank(err)) err = params.get('error');
        String state = params.get('state');
        String code = params.get('code');

        if (String.isBlank(state)) {
            res.statusCode = 400;
            res.responseBody = Blob.valueOf(buildHtml(false,
                'Security check failed (missing OAuth state parameter). Close this window and click Login with Facebook again.'));
            return;
        }

        List<WhatsApp_OAuth_Session__c> rows = [
            SELECT Id, SetupOwnerId, State_Nonce__c, Meta_App_Id__c, App_Secret__c,
                   Graph_API_Version__c, Redirect_Uri__c,
                   Access_Token_1__c, Access_Token_2__c, Access_Token_3__c, Error_Message__c,
                   LastModifiedDate
            FROM WhatsApp_OAuth_Session__c
            WHERE State_Nonce__c = :state
            LIMIT 1
        ];
        if (rows.isEmpty() || rows[0].LastModifiedDate < Datetime.now().addMinutes(-15)) {
            res.statusCode = 400;
            res.responseBody = Blob.valueOf(buildHtml(false,
                'OAuth session expired or invalid. Close this window and click Login with Facebook again.'));
            return;
        }

        CallbackOutcome outcome = processCallback(rows[0], err, code);
        res.statusCode = outcome.success ? 200 : 400;
        res.responseBody = Blob.valueOf(buildHtml(outcome.success, outcome.message));
    }

    /** Shared OAuth code-exchange and session update logic used by both Site REST and Visualforce callbacks. */
    public static CallbackOutcome processCallback(WhatsApp_OAuth_Session__c sess, String err, String code) {
        CallbackOutcome out = new CallbackOutcome();
        out.success = false;

        if (String.isNotBlank(sess.Access_Token_1__c)) {
            out.success = true;
            out.message = 'Facebook / Meta account is already connected! Return to Salesforce (this window will close automatically).';
            return out;
        }

        if (String.isNotBlank(err)) {
            sess.Error_Message__c = err.left(255);
            update sess;
            out.message = 'Facebook login was cancelled or denied: ' + err;
            return out;
        }
        if (String.isBlank(code)) {
            sess.Error_Message__c = 'No authorization code returned by Meta.';
            update sess;
            out.message = 'Meta did not return an authorization code.';
            return out;
        }

        String appSecret = String.isNotBlank(sess.App_Secret__c) ? sess.App_Secret__c : WhatsAppUtils.resolveAppSecret();
        Map<String, Object> tokenRes = WhatsAppUtils.exchangeOAuthCode(
            sess.Meta_App_Id__c, appSecret, sess.Redirect_Uri__c, code, sess.Graph_API_Version__c
        );

        if (tokenRes.get('ok') == true && String.isNotBlank((String) tokenRes.get('accessToken'))) {
            String tok = (String) tokenRes.get('accessToken');
            sess.Access_Token_1__c = tok.length() > 255 ? tok.substring(0, 255) : tok;
            sess.Access_Token_2__c = tok.length() > 255 ? (tok.length() > 510 ? tok.substring(255, 510) : tok.substring(255)) : null;
            sess.Access_Token_3__c = tok.length() > 510 ? tok.substring(510).left(255) : null;
            String detectedVer = WhatsAppUtils.validGraphVersion((String) tokenRes.get('apiVersion'));
            if (detectedVer != null) sess.Graph_API_Version__c = detectedVer;
            sess.Error_Message__c = null;
            update sess;
            out.success = true;
            out.message = 'Facebook / Meta account connected! Return to Salesforce (this window will close automatically).';
        } else {
            String msg = String.valueOf(tokenRes.get('error'));
            sess.Error_Message__c = msg != null ? msg.left(255) : 'Token exchange failed.';
            update sess;
            out.message = 'Could not complete Facebook token exchange: ' + msg;
        }
        return out;
    }

    private static String buildHtml(Boolean ok, String message) {
        String title = ok ? 'Facebook / Meta Connected' : 'Meta Connection Issue';
        String safeMsg = String.isBlank(message) ? '' : message.escapeHtml4();
        String autoClose = ok ? '<script>setTimeout(function(){window.close();},900);</script>' : '';
        return '<!DOCTYPE html><html><head><meta charset="UTF-8"><title>' + title + '</title></head>'
            + '<body style="margin:0;background:#f3f3f3;font-family:-apple-system,BlinkMacSystemFont,\'Segoe UI\',Roboto,Arial,sans-serif;">'
            + '<div style="max-width:460px;margin:48px auto;padding:24px;border-radius:8px;border:1px solid #d8dde6;background:#ffffff;text-align:center;">'
            + '<h2 style="margin:0 0 12px;color:#181818;font-size:18px;">' + title + '</h2>'
            + '<p style="margin:0 0 20px;color:#444444;font-size:14px;line-height:1.5;">' + safeMsg + '</p>'
            + '<button type="button" onclick="window.close();" style="padding:8px 18px;border-radius:4px;border:0;background:#0176d3;color:#ffffff;font-weight:600;cursor:pointer;">Close Window</button>'
            + '</div>' + autoClose + '</body></html>';
    }
}