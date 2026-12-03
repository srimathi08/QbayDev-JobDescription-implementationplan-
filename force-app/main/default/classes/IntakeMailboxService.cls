/**
 * Inbound mailbox settings for the Intake Configuration tab, 02-12-2026.
 *
 * The email service ("Service", EmailServicesFunction) and its address (EmailServicesAddress) cannot be changed with
 * Apex DML. Salesforce's REST API can change them, so this class calls the org's own API through the Named Credential
 * Intake_Self. Each admin connects once (per-user OAuth), so every change is made as that admin, with their own rights.
 *
 * Reading never needs the connection (SOQL). Only saving does. Every saved value is written to Intake_Config_Change__c
 * (Applied or Failed) after the API calls, so there is no mixed DML: the setup records are changed by the API, in a
 * separate transaction.
 *
 * Deliberately NOT editable here: attachment option (intake needs "All"), Apex class, run-as user, address name.
 */
public with sharing class IntakeMailboxService {

    public static final String NAMED_CREDENTIAL = 'Intake_Self';
    public static final String API_VERSION = 'v62.0';
    public static final String FUNCTION_NAME = 'Service';
    public static final String SECTION = 'Inbound mailbox';
    /** Where each admin connects their user (Settings > External Credentials). */
    public static final String CONNECT_URL = '/lightning/settings/personal/ExternalCredentials/home';
    public static final String CREDENTIAL_SETUP_URL = '/lightning/setup/NamedCredential/home';

    // fields of EmailServicesFunction that can be changed here
    private static final List<String> FUNCTION_FIELDS = new List<String>{
        'IsActive', 'AuthorizedSenders', 'IsAuthenticationRequired', 'AuthenticationFailureAction',
        'AuthorizationFailureAction', 'IsErrorRoutingEnabled', 'ErrorRoutingAddress'
    };
    /** Key used in the tab for the address's own on/off switch. */
    public static final String ADDRESS_ACTIVE = 'AddressIsActive';

    private static final Map<String, String> ACTION_LABELS = new Map<String, String>{
        'Bounce' => 'Send it back to the sender',
        'Discard' => 'Delete it without telling anyone',
        'Requeue' => 'Keep it and try again later'
    };

    @TestVisible private static SObject functionOverride;
    @TestVisible private static List<SObject> addressesOverride;

    // =====================================================================
    // What the tab shows
    // =====================================================================

    public class MailboxField {
        @AuraEnabled public String apiName;
        @AuraEnabled public String label;
        @AuraEnabled public String help;
        @AuraEnabled public String kind;        // toggle, senders, action, email
        @AuraEnabled public Object value;
        @AuraEnabled public List<Option> options;
        @AuraEnabled public String warning;     // shown in the review before saving a change to this field
        @AuraEnabled public Boolean warnWhenOff = false; // warning only when switched off
        @AuraEnabled public Boolean warnWhenOn = false;  // warning only when switched on
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        Option(String label, String value) { this.label = label; this.value = value; }
    }

    public class Connection {
        @AuraEnabled public Boolean connected = false;
        @AuraEnabled public String state;       // connected, not_connected, not_set_up, error
        @AuraEnabled public String message;
        @AuraEnabled public String connectUrl = CONNECT_URL;
        @AuraEnabled public String setupUrl = CREDENTIAL_SETUP_URL;
    }

    /** The editable mailbox settings with their current values (empty when the email service is missing). */
    public static List<MailboxField> fields() {
        List<MailboxField> out = new List<MailboxField>();
        SObject fn = currentFunction();
        if (fn == null) return out;
        List<SObject> addresses = currentAddresses((Id) fn.get('Id'));
        Boolean addressActive = !addresses.isEmpty();
        for (SObject a : addresses) if (a.get('IsActive') != true) addressActive = false;

        MailboxField f;
        f = field('IsActive', 'Email service is on', 'When off, Salesforce does not accept any email sent to the intake address.',
            'toggle', fn.get('IsActive'));
        f.warning = 'All incoming resumes and job descriptions stop until it is switched on again.';
        f.warnWhenOff = true;
        out.add(f);

        f = field(ADDRESS_ACTIVE, 'Intake address is on', 'The address resumes and job descriptions are sent to. When off, emails to it are refused.',
            'toggle', addressActive);
        f.warning = 'Emails sent to the intake address are refused until it is switched on again.';
        f.warnWhenOff = true;
        out.add(f);

        f = field('AuthorizedSenders', 'Accept email only from',
            'Domains (quadrobay.com) or full email addresses, one per line. Email from anyone else is refused by Salesforce before it reaches the intake.',
            'senders', fn.get('AuthorizedSenders'));
        f.warning = 'Senders that are not on this list can no longer send resumes or job descriptions by email.';
        out.add(f);

        f = field('IsAuthenticationRequired', 'Check that the sender is genuine (SPF/DKIM)',
            'Refuses email whose sender address was faked. Ask the mail team to confirm SPF/DKIM is set up for every sender domain first.',
            'toggle', fn.get('IsAuthenticationRequired'));
        f.warning = 'Email from domains without SPF/DKIM will be refused. Confirm with the mail team before switching it on.';
        f.warnWhenOn = true;
        out.add(f);

        f = field('AuthenticationFailureAction', 'Email from a sender that fails the check',
            'What happens to an email whose sender could not be confirmed as genuine.', 'action', fn.get('AuthenticationFailureAction'));
        f.options = actionOptions(EmailServicesFunction.AuthenticationFailureAction.getDescribe());
        out.add(f);

        f = field('AuthorizationFailureAction', 'Email from a sender not on the list',
            'What happens to an email from a sender that is not in "Accept email only from".', 'action', fn.get('AuthorizationFailureAction'));
        f.options = actionOptions(EmailServicesFunction.AuthorizationFailureAction.getDescribe());
        out.add(f);

        f = field('IsErrorRoutingEnabled', 'Tell someone when an email cannot be processed',
            'Salesforce forwards emails it could not process to the address below.', 'toggle', fn.get('IsErrorRoutingEnabled'));
        out.add(f);

        f = field('ErrorRoutingAddress', 'Send processing errors to', 'A team mailbox is better than a personal address.',
            'email', fn.get('ErrorRoutingAddress'));
        out.add(f);
        return out;
    }

    private static MailboxField field(String apiName, String label, String help, String kind, Object value) {
        MailboxField f = new MailboxField();
        f.apiName = apiName; f.label = label; f.help = help; f.kind = kind; f.value = value;
        return f;
    }

    private static List<Option> actionOptions(Schema.DescribeFieldResult d) {
        List<Option> out = new List<Option>();
        for (Schema.PicklistEntry p : d.getPicklistValues()) {
            if (!p.isActive()) continue;
            String label = ACTION_LABELS.containsKey(p.getValue()) ? ACTION_LABELS.get(p.getValue()) : p.getLabel();
            out.add(new Option(label, p.getValue()));
        }
        return out;
    }

    // =====================================================================
    // Connection
    // =====================================================================

    /** Checks, with a harmless read through the API, whether the current user can save mailbox settings. */
    public static Connection checkConnection() {
        Connection c = new Connection();
        SObject fn = currentFunction();
        if (fn == null) {
            c.state = 'error';
            c.message = 'The email service "' + FUNCTION_NAME + '" was not found.';
            return c;
        }
        try {
            HttpResponse r = send('GET', '/sobjects/EmailServicesFunction/' + fn.get('Id') + '?fields=Id', null);
            if (r.getStatusCode() == 200) {
                c.connected = true;
                c.state = 'connected';
                c.message = 'Connected. Changes are saved as you.';
            } else if (r.getStatusCode() == 401 || r.getStatusCode() == 403) {
                c.state = 'not_connected';
                c.message = 'Your user is not connected yet (or the connection expired). Connect it once to change these settings here.';
            } else {
                c.state = 'error';
                c.message = 'Salesforce answered ' + r.getStatusCode() + ': ' + apiError(r);
            }
        } catch (Exception e) {
            String m = e.getMessage() == null ? '' : e.getMessage();
            if (m.containsIgnoreCase('NamedCredential') && (m.containsIgnoreCase('find') || m.containsIgnoreCase('exist'))) {
                c.state = 'not_set_up';
                c.message = 'The connection "' + NAMED_CREDENTIAL + '" is not set up in this org yet. An administrator has to set it up once.';
            } else {
                c.state = 'not_connected';
                c.message = 'Your user is not connected yet (or the connection expired). Connect it once to change these settings here.';
            }
        }
        return c;
    }

    // =====================================================================
    // Saving
    // =====================================================================

    /**
     * Saves changed mailbox settings through the API.
     * @param changes  key -> new value (keys as in fields())
     * @param original key -> value shown when the page was opened (changed by someone else in between = refused)
     * @return change group id of the history rows (rows are Applied, or Failed with Salesforce's reason)
     */
    public static String save(Map<String, Object> changes, Map<String, Object> original, String groupId) {
        if (changes == null || changes.isEmpty()) throw new MailboxException('Nothing was changed.');
        SObject fn = currentFunction();
        if (fn == null) throw new MailboxException('The email service "' + FUNCTION_NAME + '" was not found.');
        List<SObject> addresses = currentAddresses((Id) fn.get('Id'));

        Map<String, MailboxField> defs = new Map<String, MailboxField>();
        for (MailboxField f : fields()) defs.put(f.apiName, f);

        Map<String, Object> clean = new Map<String, Object>();
        List<String> problems = new List<String>();
        for (String key : changes.keySet()) {
            MailboxField def = defs.get(key);
            if (def == null) throw new MailboxException('This mailbox setting cannot be changed here: ' + key);
            if (original != null && original.containsKey(key) && !sameValue(original.get(key), def.value)) {
                throw new MailboxException('"' + def.label + '" was changed by someone else since you opened this page. Please refresh and try again.');
            }
            Object v = normalise(def, changes.get(key));
            String problem = validate(def, v);
            if (problem != null) problems.add(problem);
            else if (!sameValue(v, def.value)) clean.put(key, v);
        }
        // error routing on needs an address (the new one or the one already saved)
        Boolean routingOn = clean.containsKey('IsErrorRoutingEnabled') ? clean.get('IsErrorRoutingEnabled') == true : fn.get('IsErrorRoutingEnabled') == true;
        Object routingTo = clean.containsKey('ErrorRoutingAddress') ? clean.get('ErrorRoutingAddress') : fn.get('ErrorRoutingAddress');
        if (routingOn && (routingTo == null || String.valueOf(routingTo) == '')) {
            problems.add('"Send processing errors to" needs an email address while "Tell someone when an email cannot be processed" is on.');
        }
        if (!problems.isEmpty()) throw new MailboxException(String.join(problems, ' '));
        if (clean.isEmpty()) throw new MailboxException('Nothing was changed.');

        // 1. API calls (no DML before them: Salesforce does not allow a callout after uncommitted DML)
        Map<String, Object> fnBody = new Map<String, Object>();
        for (String key : clean.keySet()) if (FUNCTION_FIELDS.contains(key)) fnBody.put(key, clean.get(key));
        if (clean.containsKey('AuthorizedSenders')) fnBody.put('AuthorizedSenders', clean.get('AuthorizedSenders'));
        Map<String, Object> addrBody = new Map<String, Object>();
        if (clean.containsKey(ADDRESS_ACTIVE)) addrBody.put('IsActive', clean.get(ADDRESS_ACTIVE));
        // the address has its own sender list; keep it the same as the email service's list
        if (clean.containsKey('AuthorizedSenders')) addrBody.put('AuthorizedSenders', clean.get('AuthorizedSenders'));

        String fnError = fnBody.isEmpty() ? null : patch('EmailServicesFunction', (Id) fn.get('Id'), fnBody);
        String addrError;
        if (!addrBody.isEmpty()) {
            if (addresses.isEmpty()) addrError = 'The email service has no address.';
            for (SObject a : addresses) {
                String e = patch('EmailServicesAddress', (Id) a.get('Id'), addrBody);
                if (e != null) addrError = e;
            }
        }

        // 2. history
        if (String.isBlank(groupId)) groupId = EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(16);
        List<Intake_Config_Change__c> log = new List<Intake_Config_Change__c>();
        for (String key : clean.keySet()) {
            MailboxField def = defs.get(key);
            Boolean onFunction = FUNCTION_FIELDS.contains(key);
            Boolean onAddress = key == ADDRESS_ACTIVE || key == 'AuthorizedSenders';
            String err = onFunction && fnError != null ? fnError : (onAddress && addrError != null ? addrError : null);
            log.add(new Intake_Config_Change__c(
                Change_Group__c = groupId,
                Section__c = SECTION,
                Setting__c = def.label.left(255),
                Setting_Key__c = 'Mailbox.' + key,
                Old_Value__c = display(def, def.value).left(5000),
                New_Value__c = display(def, clean.get(key)).left(5000),
                Status__c = err == null ? 'Applied' : 'Failed',
                Result_Message__c = err == null ? null : err.left(255)
            ));
        }
        // no exception after this point: it would roll back the history rows. A refused change is recorded as
        // Failed with Salesforce's reason, and the tab shows that reason from the history.
        insert log;
        return groupId;
    }

    /** Turns a value shown in Change history back into a value for save() (used by Restore). */
    public static Object fromDisplay(String key, String shown) {
        MailboxField def;
        for (MailboxField f : fields()) if (f.apiName == key) def = f;
        if (def == null) throw new MailboxException('This change cannot be restored here.');
        String s = shown == null ? '' : shown.trim();
        if (def.kind == 'toggle') return s == 'On';
        if (s == '(blank)') return '';
        if (def.kind == 'action') {
            for (Option o : def.options) if (o.label == s || o.value == s) return o.value;
            throw new MailboxException('This change cannot be restored here.');
        }
        if (def.kind == 'senders') return s.replace(', ', ',');
        return s;
    }

    // =====================================================================
    // Helpers
    // =====================================================================

    private static Object normalise(MailboxField def, Object raw) {
        if (def.kind == 'toggle') return raw == true || String.valueOf(raw) == 'true';
        String v = raw == null ? '' : String.valueOf(raw).trim();
        if (def.kind == 'senders') {
            List<String> parts = new List<String>();
            for (String p : v.split('[,;\\s]+')) if (String.isNotBlank(p)) parts.add(p.trim().toLowerCase().removeStart('@'));
            return String.join(parts, ',');
        }
        return v;
    }

    @TestVisible
    private static String validate(MailboxField def, Object v) {
        String s = v == null ? '' : String.valueOf(v);
        String name = '"' + def.label + '"';
        if (def.kind == 'senders') {
            if (s == '') return name + ' cannot be empty: that would let anyone send. Add at least one domain or address.';
            if (s.length() > 1000) return name + ' is too long (at most 1000 characters).';
            for (String p : s.split(',')) {
                Boolean isDomain = Pattern.matches('^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$', p);
                Boolean isEmail = Pattern.matches('^[a-z0-9._%+\'-]+@[a-z0-9.-]+\\.[a-z]{2,}$', p);
                if (!isDomain && !isEmail) return name + ': "' + p + '" is not a domain (quadrobay.com) or an email address.';
            }
        } else if (def.kind == 'email') {
            if (s != '' && !Pattern.matches('^[A-Za-z0-9._%+\'-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$', s)) {
                return name + ': "' + s + '" is not a valid email address.';
            }
        } else if (def.kind == 'action') {
            Boolean ok = false;
            for (Option o : def.options) if (o.value == s) ok = true;
            if (!ok) return name + ': choose one of the options.';
        }
        return null;
    }

    @TestVisible
    private static String display(MailboxField def, Object v) {
        if (def.kind == 'toggle') return v == true ? 'On' : 'Off';
        String s = v == null ? '' : String.valueOf(v);
        if (s == '') return '(blank)';
        if (def.kind == 'action') {
            for (Option o : def.options) if (o.value == s) return o.label;
        }
        if (def.kind == 'senders') return s.replace(',', ', ');
        return s;
    }

    private static Boolean sameValue(Object a, Object b) {
        if (a instanceof Boolean || b instanceof Boolean) {
            return (a == true || String.valueOf(a) == 'true') == (b == true || String.valueOf(b) == 'true');
        }
        String x = a == null ? '' : String.valueOf(a).trim().toLowerCase();
        String y = b == null ? '' : String.valueOf(b).trim().toLowerCase();
        return x.replaceAll('[,;\\s]+', ',') == y.replaceAll('[,;\\s]+', ',');
    }

    /** PATCH one record; returns null when Salesforce accepted it, otherwise its error in plain words. */
    private static String patch(String objectName, Id recordId, Map<String, Object> body) {
        try {
            HttpResponse r = send('POST', '/sobjects/' + objectName + '/' + recordId + '?_HttpMethod=PATCH', JSON.serialize(body));
            if (r.getStatusCode() == 204 || r.getStatusCode() == 200) return null;
            if (r.getStatusCode() == 401) return 'Your connection expired. Connect your user again and retry.';
            return apiError(r);
        } catch (Exception e) {
            return 'The connection could not be used: ' + e.getMessage();
        }
    }

    private static HttpResponse send(String method, String path, String body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + NAMED_CREDENTIAL + '/services/data/' + API_VERSION + path);
        req.setMethod(method);
        req.setTimeout(20000);
        req.setHeader('Accept', 'application/json');
        if (body != null) {
            req.setHeader('Content-Type', 'application/json');
            req.setBody(body);
        }
        return new Http().send(req);
    }

    private static String apiError(HttpResponse r) {
        String body = r.getBody();
        try {
            Object parsed = JSON.deserializeUntyped(body);
            if (parsed instanceof List<Object> && !((List<Object>) parsed).isEmpty()) {
                Map<String, Object> first = (Map<String, Object>) ((List<Object>) parsed)[0];
                return String.valueOf(first.get('message'));
            }
        } catch (Exception e) { /* not JSON */ }
        return String.isBlank(body) ? 'No details were returned.' : body.left(250);
    }

    private static SObject currentFunction() {
        if (functionOverride != null) return functionOverride;
        String functionName = FUNCTION_NAME;
        List<SObject> rows = Database.query('SELECT Id, FunctionName, IsActive, AuthorizedSenders, IsAuthenticationRequired, '
            + 'AuthenticationFailureAction, AuthorizationFailureAction, IsErrorRoutingEnabled, ErrorRoutingAddress, AttachmentOption '
            + 'FROM EmailServicesFunction WHERE FunctionName = :functionName LIMIT 1');
        return rows.isEmpty() ? null : rows[0];
    }

    private static List<SObject> currentAddresses(Id functionId) {
        if (addressesOverride != null) return addressesOverride;
        return Database.query('SELECT Id, IsActive, AuthorizedSenders FROM EmailServicesAddress WHERE FunctionId = :functionId');
    }

    public class MailboxException extends Exception {}
}