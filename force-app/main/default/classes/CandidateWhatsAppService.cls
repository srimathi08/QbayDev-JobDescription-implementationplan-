/**
 * Isolated WhatsApp Business Cloud API adapter for the Candidate Communication Center.
 * Safely reuses existing org configuration (WhatsApp_Setting__mdt when present, falling
 * back to System.Label.WhatsAppToken / WHATSAPPACCESSTOKEN / WHATSAPP_PHONE_ID) without
 * modifying WhatsAppUtils.cls or WhatsAppWebhook.cls.
 *
 * Enforces approved WhatsApp Business template sending for recruiter-initiated outreach.
 */
public with sharing class CandidateWhatsAppService {

    public static final String DEFAULT_API_VERSION = 'v20.0';
    private static final String FALLBACK_PHONE_ID = '105666505595426';
    private static final String WABA_ALIAS_ID = '1013077571894313';
    @TestVisible private static WhatsAppConfig testConfigOverride;

    public class PhoneInfo {
        @AuraEnabled public String rawPhone;
        @AuraEnabled public String e164Digits;
        @AuraEnabled public String countryCode;
        @AuraEnabled public String displayNumber;
        @AuraEnabled public Boolean isValid = false;
        @AuraEnabled public String validationError;
    }

    public class TemplateOption {
        @AuraEnabled public String name;
        @AuraEnabled public String label;
        @AuraEnabled public String language;
        @AuraEnabled public String category;
        @AuraEnabled public String bodyText;
        @AuraEnabled public Integer parameterCount = 0;
        @AuraEnabled public Boolean approvedInMeta = false;
        @AuraEnabled public String statusLabel;
    }

    public class WhatsAppConfig {
        public Boolean enabled = true;
        public String apiVersion = DEFAULT_API_VERSION;
        public String phoneNumberId;
        public String wabaId;
        public String accessToken;
        public String displayPhoneNumber;
    }

    public class WhatsAppSendResult {
        public Boolean success = false;
        public String status = 'Failed';
        public String providerMessageId;
        public String providerReference;
        public String errorMessage;
        public Integer statusCode = 0;
    }

    /** Loads active WhatsApp configuration without compile-time coupling to uncommitted metadata. */
    public static WhatsAppConfig resolveConfig() {
        if (Test.isRunningTest() && testConfigOverride != null) {
            return testConfigOverride;
        }
        WhatsAppConfig cfg = new WhatsAppConfig();
        try {
            if (Schema.getGlobalDescribe().containsKey('WhatsApp_Setting__mdt')) {
                List<SObject> rows = Database.query(
                    'SELECT WhatsApp_Enabled__c, Graph_API_Version__c, Phone_Number_Id__c, '
                    + 'WABA_Id__c, Access_Token__c, Display_Phone_Number__c '
                    + 'FROM WhatsApp_Setting__mdt WHERE DeveloperName = \'Default\' LIMIT 1'
                );
                if (!rows.isEmpty()) {
                    SObject row = rows[0];
                    Object en = row.get('WhatsApp_Enabled__c');
                    if (en instanceof Boolean) cfg.enabled = (Boolean) en;
                    String ver = (String) row.get('Graph_API_Version__c');
                    if (String.isNotBlank(ver)) cfg.apiVersion = ver.trim();
                    String pid = (String) row.get('Phone_Number_Id__c');
                    if (String.isNotBlank(pid)) cfg.phoneNumberId = pid.trim();
                    String wid = (String) row.get('WABA_Id__c');
                    if (String.isNotBlank(wid)) cfg.wabaId = wid.trim();
                    String tok = (String) row.get('Access_Token__c');
                    if (String.isNotBlank(tok)) cfg.accessToken = tok.trim();
                    String disp = (String) row.get('Display_Phone_Number__c');
                    if (String.isNotBlank(disp)) cfg.displayPhoneNumber = disp.trim();
                }
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateWhatsAppService', 'resolveConfig');
        }

        if (String.isBlank(cfg.accessToken)) {
            String lbl = System.Label.WhatsAppToken;
            if (String.isBlank(lbl)) lbl = System.Label.WHATSAPPACCESSTOKEN;
            cfg.accessToken = String.isNotBlank(lbl) ? lbl.trim() : null;
        }
        if (String.isBlank(cfg.phoneNumberId)) {
            String lblPhone = System.Label.WHATSAPP_PHONE_ID;
            cfg.phoneNumberId = String.isNotBlank(lblPhone) ? lblPhone.trim() : null;
        }
        if (String.isBlank(cfg.phoneNumberId) || cfg.phoneNumberId == WABA_ALIAS_ID) {
            cfg.phoneNumberId = FALLBACK_PHONE_ID;
        }
        return cfg;
    }

    /**
     * Parses a candidate phone number for WhatsApp Cloud API (digits only with country code).
     * Requires explicit country code (e.g., +91... or 11-15 digits) so messages never route to the wrong country.
     */
    public static PhoneInfo parsePhone(String rawPhone) {
        PhoneInfo info = new PhoneInfo();
        info.rawPhone = rawPhone;
        if (String.isBlank(rawPhone)) {
            info.validationError = 'Candidate mobile/WhatsApp number is missing.';
            return info;
        }
        String trimmed = rawPhone.trim();
        String digits = trimmed.replaceAll('[^0-9]', '');
        if (digits.startsWith('00') && digits.length() > 2) {
            digits = digits.substring(2);
        }
        if (digits.length() < 10 || digits.length() > 15) {
            info.validationError = 'Phone number must contain 10 to 15 digits with country code (e.g., +91 9876543210).';
            return info;
        }
        // Require explicit country code unless 11-15 digits already include it
        Boolean hasExplicitPlus = trimmed.startsWith('+');
        if (!hasExplicitPlus && digits.length() == 10) {
            info.validationError = 'Country code is missing on the candidate number (e.g., +91 or +1). Update the number with country code before sending WhatsApp.';
            return info;
        }

        info.e164Digits = digits;
        Integer ccLen = digits.startsWith('1') ? 1 : (digits.length() > 11 ? digits.length() - 10 : 2);
        if (ccLen < 1) ccLen = 1;
        if (ccLen > 3) ccLen = 3;
        info.countryCode = '+' + digits.left(ccLen);
        info.displayNumber = '+' + digits.left(ccLen) + ' ' + digits.substring(ccLen);
        info.isValid = true;
        return info;
    }

    /**
     * Fetches Meta-approved WhatsApp Business templates when WABA_Id__c and token are configured.
     * Falls back to catalog entries marked unverified if Meta template API is unavailable.
     */
    public static List<TemplateOption> getApprovedTemplates() {
        List<TemplateOption> catalog = defaultTemplateCatalog();
        WhatsAppConfig cfg = resolveConfig();
        if (!cfg.enabled || String.isBlank(cfg.wabaId) || String.isBlank(cfg.accessToken)) {
            return catalog;
        }

        HttpRequest req = new HttpRequest();
        req.setEndpoint('https://graph.facebook.com/' + EncodingUtil.urlEncode(cfg.apiVersion, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(cfg.wabaId, 'UTF-8')
            + '/message_templates?status=APPROVED&limit=100');
        req.setMethod('GET');
        req.setHeader('Authorization', 'Bearer ' + cfg.accessToken);
        req.setTimeout(15000);

        try {
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() >= 200 && res.getStatusCode() < 300 && String.isNotBlank(res.getBody())) {
                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
                List<Object> data = parsed != null ? (List<Object>) parsed.get('data') : null;
                if (data != null && !data.isEmpty()) {
                    List<TemplateOption> metaTemplates = new List<TemplateOption>();
                    for (Object item : data) {
                        Map<String, Object> tm = (Map<String, Object>) item;
                        if (tm == null) continue;
                        String status = (String) tm.get('status');
                        if (status != 'APPROVED') continue;
                        TemplateOption opt = new TemplateOption();
                        opt.name = (String) tm.get('name');
                        opt.label = humanizeTemplateName(opt.name);
                        opt.language = String.isNotBlank((String) tm.get('language')) ? (String) tm.get('language') : 'en_US';
                        opt.category = (String) tm.get('category');
                        opt.bodyText = extractBodyComponent((List<Object>) tm.get('components'));
                        opt.parameterCount = countPositionalPlaceholders(opt.bodyText);
                        opt.approvedInMeta = true;
                        opt.statusLabel = 'Approved in Meta';
                        metaTemplates.add(opt);
                    }
                    if (!metaTemplates.isEmpty()) {
                        return metaTemplates;
                    }
                }
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateWhatsAppService', 'getApprovedTemplates');
        }
        return catalog;
    }

    /** Sends a Meta-approved WhatsApp template message to an opted-in candidate number. */
    public static WhatsAppSendResult sendApprovedTemplate(
        String e164Digits,
        String templateName,
        String languageCode,
        List<String> bodyParameters
    ) {
        WhatsAppSendResult out = new WhatsAppSendResult();
        WhatsAppConfig cfg = resolveConfig();
        if (!cfg.enabled) {
            out.errorMessage = 'WhatsApp messaging is currently disabled in WhatsApp_Setting__mdt.';
            return out;
        }
        if (String.isBlank(cfg.accessToken) || String.isBlank(cfg.phoneNumberId)) {
            out.errorMessage = 'WhatsApp provider configuration (Phone Number ID or Access Token) is missing.';
            return out;
        }
        if (String.isBlank(e164Digits) || String.isBlank(templateName)) {
            out.errorMessage = 'Recipient WhatsApp number and approved template name are required.';
            return out;
        }

        String lang = String.isNotBlank(languageCode) ? languageCode.trim() : 'en_US';
        List<Object> params = new List<Object>();
        if (bodyParameters != null) {
            for (String p : bodyParameters) {
                if (String.isBlank(p)) {
                    out.errorMessage = 'All required WhatsApp template variables must be populated before sending.';
                    return out;
                }
                params.add(new Map<String, Object>{
                    'type' => 'text',
                    'text' => p.trim()
                });
            }
        }

        Map<String, Object> templatePayload = new Map<String, Object>{
            'name' => templateName.trim(),
            'language' => new Map<String, Object>{ 'code' => lang }
        };
        if (!params.isEmpty()) {
            templatePayload.put('components', new List<Object>{
                new Map<String, Object>{
                    'type' => 'body',
                    'parameters' => params
                }
            });
        }

        Map<String, Object> bodyPayload = new Map<String, Object>{
            'messaging_product' => 'whatsapp',
            'recipient_type' => 'individual',
            'to' => e164Digits,
            'type' => 'template',
            'template' => templatePayload
        };

        HttpRequest req = new HttpRequest();
        req.setEndpoint('https://graph.facebook.com/' + EncodingUtil.urlEncode(cfg.apiVersion, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(cfg.phoneNumberId, 'UTF-8') + '/messages');
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('Authorization', 'Bearer ' + cfg.accessToken);
        req.setTimeout(20000);
        req.setBody(JSON.serialize(bodyPayload));

        try {
            HttpResponse res = new Http().send(req);
            out.statusCode = res.getStatusCode();
            String respBody = res.getBody();
            out.providerReference = respBody != null ? respBody.left(32000) : null;

            if (res.getStatusCode() >= 200 && res.getStatusCode() < 300) {
                Map<String, Object> parsed = String.isNotBlank(respBody)
                    ? (Map<String, Object>) JSON.deserializeUntyped(respBody)
                    : null;
                List<Object> messages = parsed != null ? (List<Object>) parsed.get('messages') : null;
                String wamid;
                String msgStatus;
                if (messages != null && !messages.isEmpty()) {
                    Map<String, Object> firstMsg = (Map<String, Object>) messages[0];
                    wamid = firstMsg != null ? (String) firstMsg.get('id') : null;
                    msgStatus = firstMsg != null ? (String) firstMsg.get('message_status') : null;
                }
                out.success = true;
                out.providerMessageId = wamid;
                out.status = (msgStatus == 'accepted') ? 'Queued' : 'Sent';
            } else {
                out.status = 'Failed';
                out.errorMessage = extractMetaError(respBody, res.getStatusCode());
                UtilityClass.createElog(
                    new CalloutException('WhatsApp template send failed (' + res.getStatusCode() + '): ' + out.errorMessage),
                    'CandidateWhatsAppService',
                    'sendApprovedTemplate'
                );
            }
        } catch (Exception e) {
            out.status = 'Failed';
            out.errorMessage = e.getMessage();
            UtilityClass.createElog(e, 'CandidateWhatsAppService', 'sendApprovedTemplate');
        }
        return out;
    }

    /** Renders preview text by substituting {{1}}, {{2}}, ... placeholders with parameter values. */
    public static String renderTemplatePreview(String bodyText, List<String> params) {
        if (String.isBlank(bodyText)) return '';
        String out = bodyText;
        if (params != null) {
            for (Integer i = 0; i < params.size(); i++) {
                String placeholder = '{{' + (i + 1) + '}}';
                String replacement = String.isNotBlank(params[i]) ? params[i] : placeholder;
                out = out.replace(placeholder, replacement);
            }
        }
        return out;
    }

    private static List<TemplateOption> defaultTemplateCatalog() {
        return new List<TemplateOption>{
            buildCatalog('candidate_introduction', 'Candidate Introduction',
                'Hi {{1}}, this is {{2}} from Quadrobay Recruiting reaching out regarding {{3}}. Please let us know a good time to connect.', 3),
            buildCatalog('interview_invitation', 'Interview Invitation',
                'Hi {{1}}, you are invited for an interview for {{2}} on {{3}} at {{4}}. Please reply to confirm.', 4),
            buildCatalog('interview_reminder', 'Interview Reminder',
                'Hi {{1}}, reminder for your {{2}} interview scheduled on {{3}} at {{4}}.', 4),
            buildCatalog('job_opportunity', 'Job Opportunity',
                'Hi {{1}}, we have an opening for {{2}} at {{3}} that matches your profile. Reply if you are interested.', 3),
            buildCatalog('document_request', 'Document Request',
                'Hi {{1}}, please share the requested documents for {{2}} at your earliest convenience. Contact {{3}} for help.', 3),
            buildCatalog('application_status', 'Application Status',
                'Hi {{1}}, here is an update on your {{2}} application: {{3}}.', 3),
            buildCatalog('interview_feedback', 'Interview Feedback',
                'Hi {{1}}, thank you for interviewing for {{2}}. Our team has shared an update: {{3}}.', 3),
            buildCatalog('custom_approved_template', 'Custom Approved Template',
                'Hi {{1}}, {{2}}', 2)
        };
    }

    private static TemplateOption buildCatalog(String name, String label, String bodyText, Integer paramCount) {
        TemplateOption opt = new TemplateOption();
        opt.name = name;
        opt.label = label;
        opt.language = 'en_US';
        opt.category = 'UTILITY';
        opt.bodyText = bodyText;
        opt.parameterCount = paramCount;
        opt.approvedInMeta = false;
        opt.statusLabel = 'Requires Meta Approval Match';
        return opt;
    }

    private static String extractBodyComponent(List<Object> components) {
        if (components == null) return '';
        for (Object c : components) {
            Map<String, Object> cm = (Map<String, Object>) c;
            if (cm != null && String.valueOf(cm.get('type')).equalsIgnoreCase('BODY')) {
                return (String) cm.get('text');
            }
        }
        return '';
    }

    private static Integer countPositionalPlaceholders(String bodyText) {
        if (String.isBlank(bodyText)) return 0;
        Matcher m = Pattern.compile('\\{\\{(\\d+)\\}\\}').matcher(bodyText);
        Integer maxIdx = 0;
        while (m.find()) {
            Integer idx = Integer.valueOf(m.group(1));
            if (idx > maxIdx) maxIdx = idx;
        }
        return maxIdx;
    }

    private static String humanizeTemplateName(String apiName) {
        if (String.isBlank(apiName)) return 'Template';
        List<String> words = apiName.replace('_', ' ').split('\\s+');
        List<String> titled = new List<String>();
        for (String w : words) {
            if (String.isBlank(w)) continue;
            titled.add(w.substring(0, 1).toUpperCase() + (w.length() > 1 ? w.substring(1).toLowerCase() : ''));
        }
        return String.join(titled, ' ');
    }

    private static String extractMetaError(String respBody, Integer statusCode) {
        if (String.isNotBlank(respBody)) {
            try {
                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(respBody);
                Map<String, Object> err = parsed != null ? (Map<String, Object>) parsed.get('error') : null;
                if (err != null && String.isNotBlank((String) err.get('message'))) {
                    return 'HTTP ' + statusCode + ': ' + (String) err.get('message');
                }
            } catch (Exception ignore) {}
        }
        return 'WhatsApp API error (HTTP ' + statusCode + ').';
    }
}