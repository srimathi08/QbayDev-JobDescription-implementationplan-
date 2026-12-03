/**
 * Handles the Facebook / Meta OAuth redirect (/apex/MetaOAuthCallback?code=...&state=...),
 * verifies the per-user CSRF nonce in WhatsApp_OAuth_Session__c, exchanges the authorization
 * code for a long-lived access token server-side, and stores it temporarily for WhatsAppConfigController.
 */
public with sharing class MetaOAuthCallbackController {

    public Boolean success { get; private set; }
    public String statusMessage { get; private set; }

    public PageReference completeCallback() {
        success = false;
        Map<String, String> params = ApexPages.currentPage().getParameters();
        String err = params.get('error_description');
        if (String.isBlank(err)) err = params.get('error');
        String state = params.get('state');
        String code = params.get('code');

        WhatsApp_OAuth_Session__c sess = WhatsAppConfigController.queryOAuthSession();
        if (sess == null || sess.Id == null || String.isBlank(sess.State_Nonce__c) || sess.State_Nonce__c != state) {
            statusMessage = 'Security check failed (OAuth state mismatch or session expired; '
                + 'sessionFound=' + (sess != null)
                + ', stateReceived=' + String.isNotBlank(state)
                + ', codeReceived=' + String.isNotBlank(code)
                + '). Close this window and start Facebook login again.';
            if (sess != null && sess.Id != null) {
                sess.Error_Message__c = statusMessage.left(255);
                update sess;
            }
            return null;
        }

        MetaOAuthCallbackRest.CallbackOutcome outcome = MetaOAuthCallbackRest.processCallback(sess, err, code);
        success = outcome.success;
        statusMessage = outcome.message;
        return null;
    }
}