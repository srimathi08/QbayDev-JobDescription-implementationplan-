/**
 * WhatsApp Configuration tab controller (whatsAppConfiguration LWC).
 *
 * Follows the same pattern as IntakeConfigController for Email:
 *   - WhatsApp_Setting__mdt "Default"  (WhatsApp on/off, Meta connection, replies, wording)
 *   - Intake_Setting__mdt "Default"    (internal restriction, allowed domains, file limits, retries)
 *   - Internal User WhatsApp directory (active domain Users + inline MobilePhone update)
 *   - Live Meta connection check, test message ping, retry job control, health checks, and history
 *
 * Saving custom metadata uses Metadata.Operations.enqueueDeployment with IntakeConfigDeployCallback
 * and records every change in Intake_Config_Change__c (secrets are masked in both UI and history).
 */
public with sharing class WhatsAppConfigController {

    public static final String PERMISSION_WA = 'Manage_WhatsApp_Configuration';
    public static final String PERMISSION_INTAKE = 'Manage_Intake_Configuration';
    public static final String SETTING_RECORD = 'Intake_Setting.Default';
    public static final String WA_RECORD = 'WhatsApp_Setting.Default';
    public static final String PROFILE_PREFIX = 'WhatsApp_Meta_Profile.';
    private static final String SECRET_SENTINEL = '********';
    private static final Set<String> SECRET_CRED_FIELDS = new Set<String>{
        'Access_Token__c', 'App_Secret__c', 'Verify_Token__c'
    };
    @TestVisible private static Boolean permissionOverride;
    @TestVisible private static Id lastDeployId;

    public class Field {
        @AuraEnabled public String apiName;
        @AuraEnabled public String record;        // 'whatsapp' or 'setting'
        @AuraEnabled public String section;
        @AuraEnabled public String label;
        @AuraEnabled public String help;
        @AuraEnabled public String kind;          // toggle, number, text, longtext, secret, domains, choices
        @AuraEnabled public Object value;
        @AuraEnabled public Boolean hasSecret = false;
        @AuraEnabled public String defaultText;
        @AuraEnabled public String requiredText;
        @AuraEnabled public Decimal min;
        @AuraEnabled public Decimal max;
        @AuraEnabled public String unit;
        @AuraEnabled public List<Option> options;
        @AuraEnabled public Boolean advanced = false;
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        Option(String label, String value) { this.label = label; this.value = value; }
    }

    public class TemplateEventInfo {
        @AuraEnabled public String eventKey;
        @AuraEnabled public String label;
        @AuraEnabled public String category;
        @AuraEnabled public String description;
        @AuraEnabled public String defaultBody;
        @AuraEnabled public String defaultButtonsJson;
        @AuraEnabled public List<String> tokens;
    }

    public class Check {
        @AuraEnabled public String level;   // ok, warning, error
        @AuraEnabled public String title;
        @AuraEnabled public String detail;
        @AuraEnabled public String setupUrl;
        Check(String level, String title, String detail, String setupUrl) {
            this.level = level; this.title = title; this.detail = detail; this.setupUrl = setupUrl;
        }
    }

    public class UserEntry {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String email;
        @AuraEnabled public String profileName;
        @AuraEnabled public String mobilePhone;
        @AuraEnabled public String phone;
        @AuraEnabled public String digits;
        @AuraEnabled public String status;        // Ready, Missing, Duplicate
        @AuraEnabled public String statusDetail;
    }

    public class SubmissionPage {
        @AuraEnabled public List<Map<String, Object>> rows = new List<Map<String, Object>>();
        @AuraEnabled public Integer pageNumber = 1;
        @AuraEnabled public Integer pageSize = 15;
        @AuraEnabled public Integer totalRecords = 0;
        @AuraEnabled public Integer totalPages = 1;
        @AuraEnabled public String statusFilter = 'All';
        @AuraEnabled public Map<String, Integer> statusCounts = new Map<String, Integer>();
    }

    public class Config {
        @AuraEnabled public Boolean canEdit = false;
        @AuraEnabled public String displayPhoneNumber;
        @AuraEnabled public String webhookUrl;
        @AuraEnabled public String myPhone;
        @AuraEnabled public List<Field> fields = new List<Field>();
        @AuraEnabled public List<Check> checks = new List<Check>();
        @AuraEnabled public Map<String, Object> connectionInfo = new Map<String, Object>();
        @AuraEnabled public List<Map<String, Object>> profiles = new List<Map<String, Object>>();
        @AuraEnabled public String activeProfile;
        @AuraEnabled public String oauthRedirectUri;
        @AuraEnabled public Map<String, Object> retryJob = new Map<String, Object>();
        @AuraEnabled public List<UserEntry> users = new List<UserEntry>();
        @AuraEnabled public List<Map<String, Object>> activity = new List<Map<String, Object>>();
        @AuraEnabled public List<Map<String, Object>> recentSubmissions = new List<Map<String, Object>>();
        @AuraEnabled public SubmissionPage submissionsPage = new SubmissionPage();
        @AuraEnabled public List<Map<String, Object>> errors = new List<Map<String, Object>>();
        @AuraEnabled public List<Intake_Config_Change__c> history = new List<Intake_Config_Change__c>();
        @AuraEnabled public Boolean applying = false;
    }

    @AuraEnabled
    public static Config getConfig() {
        Config c = new Config();
        c.canEdit = canEdit();
        Intake_Setting__mdt s = Intake_Setting__mdt.getInstance('Default');
        WhatsApp_Setting__mdt w = queryWhatsAppSetting();

        c.displayPhoneNumber = (w != null && String.isNotBlank(w.Display_Phone_Number__c))
            ? w.Display_Phone_Number__c.trim()
            : null;

        c.fields = buildFields(s, w);
        loadConnectionInfo(c, w);
        loadRetryJob(c);
        loadUsers(c, s);
        loadActivity(c);
        loadMyPhone(c);

        c.history = [
            SELECT Id, Name, Section__c, Setting__c, Setting_Key__c, Old_Value__c, New_Value__c, Status__c,
                   Result_Message__c, Change_Group__c, CreatedDate, CreatedBy.Name
            FROM Intake_Config_Change__c
            ORDER BY CreatedDate DESC, Name DESC
            LIMIT 100
        ];
        for (Intake_Config_Change__c h : c.history) {
            if (h.Status__c == 'Applying' && h.CreatedDate > Datetime.now().addMinutes(-15)) c.applying = true;
        }
        c.checks = buildChecks(s, w, c);
        return c;
    }

    @AuraEnabled
    public static Map<String, String> getPreview() {
        return WhatsAppWebhook.previewReplies();
    }

    // =====================================================================
    // Field catalogue
    // =====================================================================

    private static List<Field> buildFields(Intake_Setting__mdt s, WhatsApp_Setting__mdt w) {
        List<Field> out = new List<Field>();

        // ---- general
        out.add(f('whatsapp', 'WhatsApp_Enabled__c', 'general', 'WhatsApp ingestion is on',
            'When off, incoming WhatsApp messages are acknowledged without downloading files or starting AI processing.',
            'toggle', w == null ? true : w.WhatsApp_Enabled__c, 'On', null, null, null));
        out.add(f('setting', 'Enabled__c', 'general', 'Shared AI intake pipeline is on',
            'Master switch shared with Email and Qbay Home upload. Turning this off pauses processing across all channels.',
            'toggle', s == null ? true : s.Enabled__c, 'On', null, null, null));

        // ---- who can send
        out.add(f('setting', 'Restrict_WhatsApp_To_Internal__c', 'senders', 'Only internal users may send by WhatsApp',
            'On: only active users whose Email domain and Phone/MobilePhone match are processed. Off: any WhatsApp sender can submit.',
            'toggle', s == null ? true : s.Restrict_WhatsApp_To_Internal__c, 'On', null, null, null));
        out.add(f('setting', 'Acknowledgement_Domains__c', 'senders', 'Allowed internal email domains',
            'Active Salesforce users must have an email ending in one of these domains (shared with Email reply domains).',
            'domains', s?.Acknowledgement_Domains__c, 'quadrobay.com', null, null, null));

        // ---- files & text
        Field ext = f('setting', 'Allowed_Extensions__c', 'files', 'File types accepted on WhatsApp',
            'Resumes and job descriptions in these formats are processed (shared with Email and Qbay Home).',
            'choices', s?.Allowed_Extensions__c, 'PDF and DOCX', null, null, null);
        ext.options = new List<Option>{ new Option('PDF', 'pdf'), new Option('Word (DOCX)', 'docx') };
        out.add(ext);
        out.add(f('setting', 'Max_Upload_File_MB__c', 'files', 'Largest WhatsApp document accepted',
            'Documents above this size are rejected immediately without downloading.',
            'number', s?.Max_Upload_File_MB__c, '10', 1, 10, 'MB'));
        out.add(f('setting', 'Min_Body_Length__c', 'files', 'Shortest WhatsApp text read as a JD or resume',
            'Plain WhatsApp messages shorter than this (with no attachment) are rejected cleanly.',
            'number', s?.Min_Body_Length__c, '300', 50, 20000, 'characters'));

        // ---- retries
        Field ch = f('setting', 'Retry_Channels__c', 'retry', 'Retry failed files automatically for',
            'Failed or stuck records in checked channels are retried by the hourly job.',
            'choices', s?.Retry_Channels__c, 'Email', null, null, null);
        ch.options = new List<Option>{
            new Option('Email', 'Email'),
            new Option('WhatsApp', 'WhatsApp'),
            new Option('Qbay Home upload', 'UI Upload')
        };
        out.add(ch);
        out.add(f('setting', 'Max_Retries__c', 'retry', 'Number of automatic retries',
            'WhatsApp final failure reply waits until automatic retries reach this limit.',
            'number', s?.Max_Retries__c, '2', 0, 5, 'retries'));
        out.add(f('setting', 'Retry_Lookback_Days__c', 'retry', 'Stop retrying after',
            'Submissions older than this are no longer retried.',
            'number', s?.Retry_Lookback_Days__c, '3', 1, 14, 'days'));
        Field runMin = f('setting', 'Retry_Run_Minute__c', 'retry', 'Hourly job runs at minute',
            'Minute of every hour when the retry job runs. Click "Apply new time" below after changing.',
            'number', s?.Retry_Run_Minute__c, '17', 0, 59, 'past the hour');
        runMin.advanced = true;
        out.add(runMin);

        // ---- replies
        out.add(f('whatsapp', 'Send_Welcome_Menu__c', 'replies', 'Send interactive Welcome menu',
            'On: greetings or short messages reply with an interactive Welcome card asking for Resume, Job Description, or Content Text.',
            'toggle', w == null ? true : w.Send_Welcome_Menu__c, 'On', null, null, null));
        out.add(f('whatsapp', 'Send_Welcome_Image__c', 'replies', 'Send welcoming mascot image',
            'On: sends the Quadrobay welcoming illustration before the interactive menu card on new conversations.',
            'toggle', w == null ? true : w.Send_Welcome_Image__c, 'On', null, null, null));
        out.add(f('whatsapp', 'Send_Receipt_Reply__c', 'replies', 'Send immediate receipt reply',
            'Sends a quick confirmation on WhatsApp as soon as a document or long text is queued.',
            'toggle', w == null ? true : w.Send_Receipt_Reply__c, 'On', null, null, null));
        out.add(f('whatsapp', 'Send_Final_Reply__c', 'replies', 'Send final outcome reply',
            'Sends the Candidate or Job Description link, duplicate notice, or rejection reason once finished.',
            'toggle', w == null ? true : w.Send_Final_Reply__c, 'On', null, null, null));

        // ---- wording
        out.add(f('whatsapp', 'Use_Custom_Wording__c', 'wording', 'Use custom WhatsApp reply wording',
            'On: WhatsApp replies use your texts below. Off: the built-in Salesforce wording is used.',
            'toggle', w == null ? false : w.Use_Custom_Wording__c, 'Off', null, null, null));
        out.add(f('whatsapp', 'Welcome_Title_Text__c', 'wording', 'Welcome menu title',
            'Bold heading at the top of the interactive Welcome card.',
            'text', w?.Welcome_Title_Text__c, WhatsAppWebhook.DEFAULT_WELCOME_TITLE, null, 255, null));

        Field welcomeBody = f('whatsapp', 'Welcome_Body_Text__c', 'wording', 'Welcome menu prompt',
            'Shown below the Welcome title before the 3 choice buttons. Must keep {0} for the sender name.',
            'longtext', w?.Welcome_Body_Text__c, WhatsAppWebhook.DEFAULT_WELCOME_BODY, null, 1000, null);
        welcomeBody.requiredText = '{0}';
        out.add(welcomeBody);

        Field welcomeLogo = f('whatsapp', 'Welcome_Logo_Url__c', 'wording', 'Welcome card logo image URL',
            'Public HTTPS image URL shown at the top of the Welcome card. Leave blank to use the built-in Quadrobay logo (QBFullLogo).',
            'text', w?.Welcome_Logo_Url__c, 'Built-in Quadrobay logo (QBFullLogo)', null, 255, null);
        welcomeLogo.advanced = true;
        out.add(welcomeLogo);

        Field welcomeGreetImg = f('whatsapp', 'Welcome_Greeting_Image_Url__c', 'wording', 'Welcoming mascot image URL',
            'Public HTTPS image URL for the greeting character sent before the Welcome menu. Leave blank for the built-in illustration.',
            'text', w?.Welcome_Greeting_Image_Url__c, 'Built-in welcoming illustration', null, 255, null);
        welcomeGreetImg.advanced = true;
        out.add(welcomeGreetImg);

        Field docRcpt = f('whatsapp', 'Receipt_Document_Text__c', 'wording', 'Immediate receipt reply (Document)',
            'Sent immediately after receiving a PDF or DOCX. Must keep {0} for the file name.',
            'longtext', w?.Receipt_Document_Text__c, WhatsAppWebhook.DEFAULT_RECEIPT_DOC, null, 1000, null);
        docRcpt.requiredText = '{0}';
        out.add(docRcpt);

        out.add(f('whatsapp', 'Receipt_Message_Text__c', 'wording', 'Immediate receipt reply (Long text)',
            'Sent immediately after receiving a text resume or job description.',
            'longtext', w?.Receipt_Message_Text__c, WhatsAppWebhook.DEFAULT_RECEIPT_MSG, null, 1000, null));
        out.add(f('whatsapp', 'Final_Intro_Text__c', 'wording', 'Final summary opening line',
            'First line of final outcome WhatsApp replies.',
            'longtext', w?.Final_Intro_Text__c, WhatsAppWebhook.DEFAULT_FINAL_INTRO, null, 1000, null));
        out.add(f('whatsapp', 'Final_Footer_Text__c', 'wording', 'Final summary closing line',
            'Closing line at the bottom of final WhatsApp replies.',
            'longtext', w?.Final_Footer_Text__c, WhatsAppWebhook.DEFAULT_FINAL_FOOTER, null, 1000, null));
        out.add(f('whatsapp', 'Unauthorized_Text__c', 'wording', 'Unregistered sender reply',
            'Sent when Restrict WhatsApp To Internal Users is on and the sender phone is not on any active user.',
            'longtext', w?.Unauthorized_Text__c, WhatsAppWebhook.DEFAULT_UNAUTHORIZED, null, 1000, null));

        // ---- Facebook / Meta account & webhook
        out.add(f('whatsapp', 'Account_Label__c', 'connection', 'Facebook / Meta account name',
            'Friendly name to identify which Facebook Meta Business account is active (for example, Production or Sandbox).',
            'text', w?.Account_Label__c, 'Default', null, 100, null));
        out.add(f('whatsapp', 'Display_Phone_Number__c', 'connection', 'WhatsApp Business display number',
            'Captured automatically from Meta on Login with Facebook.',
            'text', w?.Display_Phone_Number__c, '(not configured)', null, 40, null));
        out.add(f('whatsapp', 'Meta_App_Id__c', 'connection', 'Meta App ID',
            'App ID from the Meta Developer Portal. Required to start Facebook OAuth login and register webhooks.',
            'text', w?.Meta_App_Id__c, '(not configured)', null, 60, null));
        out.add(f('whatsapp', 'WABA_Id__c', 'connection', 'WhatsApp Business Account (WABA) ID',
            'Captured automatically from Meta Business Portfolio on Login with Facebook.',
            'text', w?.WABA_Id__c, '(not configured)', null, 80, null));
        out.add(f('whatsapp', 'Phone_Number_Id__c', 'connection', 'Meta Phone Number ID',
            'Captured automatically from Meta WABA on Login with Facebook and used for outbound Graph API calls.',
            'text', w?.Phone_Number_Id__c, '(not configured)', null, 80, null));

        String activeToken = WhatsAppUtils.resolveAccessToken();
        Field tok = f('whatsapp', 'Access_Token__c', 'connection', 'Meta Access Token',
            'Captured automatically on Login with Facebook (or paste a Business System User token). Leave empty to keep existing.',
            'secret', '', String.isNotBlank(activeToken) ? 'Saved (' + maskSecret(activeToken) + ')' : '(not configured)', null, 2000, null);
        tok.hasSecret = String.isNotBlank(activeToken);
        out.add(tok);

        String activeSecret = WhatsAppUtils.resolveAppSecret();
        Field sec = f('whatsapp', 'App_Secret__c', 'connection', 'Meta App Secret',
            'Used to exchange OAuth codes and verify X-Hub-Signature-256 on inbound webhooks. Leave empty to keep existing.',
            'secret', '', String.isNotBlank(activeSecret) ? 'Saved (' + maskSecret(activeSecret) + ')' : '(not configured)', null, 255, null);
        sec.hasSecret = String.isNotBlank(activeSecret);
        out.add(sec);

        out.add(f('whatsapp', 'Verify_Token__c', 'connection', 'Webhook Verify Token',
            'Auto-generated on Facebook login if blank. Must match the Verify Token registered in Meta Webhooks.',
            'text', WhatsAppUtils.resolveVerifyToken(), '(auto-generated on connect)', null, 255, null));

        Field apiVer = f('whatsapp', 'Graph_API_Version__c', 'connection', 'Meta Graph API version',
            'Captured dynamically from Meta Graph API response headers (e.g. v21.0).',
            'text', w?.Graph_API_Version__c, '(auto-detected on connect)', null, 20, null);
        apiVer.advanced = true;
        out.add(apiVer);

        return out;
    }

    private static Field f(String record, String apiName, String section, String label, String help, String kind,
            Object value, String defaultText, Decimal min, Decimal max, String unit) {
        Field x = new Field();
        x.record = record; x.apiName = apiName; x.section = section; x.label = label; x.help = help; x.kind = kind;
        x.value = value; x.defaultText = defaultText; x.min = min; x.max = max; x.unit = unit;
        return x;
    }

    // =====================================================================
    // Read-only diagnostics, user directory & activity
    // =====================================================================

    private static void loadConnectionInfo(Config c, WhatsApp_Setting__mdt w) {
        String activePhoneId = WhatsAppUtils.resolvePhoneId();
        String activeToken = WhatsAppUtils.resolveAccessToken();
        Boolean hasActiveToken = String.isNotBlank(activeToken) || WhatsAppUtils.hasNamedCredentialToken();
        String activeWaba = WhatsAppUtils.resolveWabaId();
        String activeAppId = WhatsAppUtils.resolveAppId();
        String activeVer = (w != null && String.isNotBlank(w.Graph_API_Version__c)) ? w.Graph_API_Version__c.trim() : null;
        String verifyToken = WhatsAppUtils.resolveVerifyToken();
        String appSecret = WhatsAppUtils.resolveAppSecret();

        Boolean hasCustomAccount = hasActiveToken
            || String.isNotBlank(appSecret)
            || String.isNotBlank(verifyToken)
            || (w != null && (
                String.isNotBlank(w.Account_Label__c)
                || String.isNotBlank(w.Meta_App_Id__c)
                || String.isNotBlank(w.WABA_Id__c)
                || String.isNotBlank(w.Phone_Number_Id__c)
                || String.isNotBlank(w.Graph_API_Version__c)
                || String.isNotBlank(w.Display_Phone_Number__c)
            ));

        c.connectionInfo.put('accountLabel', (w != null && String.isNotBlank(w.Account_Label__c)) ? w.Account_Label__c.trim() : 'Not Connected');
        c.connectionInfo.put('activeProfile', w?.Active_Profile__c);
        c.activeProfile = w?.Active_Profile__c;
        c.oauthRedirectUri = resolveOAuthRedirectUri();
        c.connectionInfo.put('appId', activeAppId);
        c.connectionInfo.put('wabaId', activeWaba);
        c.connectionInfo.put('apiVersion', activeVer);
        c.connectionInfo.put('displayPhoneNumber', c.displayPhoneNumber);
        c.connectionInfo.put('hasCustomAccount', hasCustomAccount);
        c.connectionInfo.put('phoneId', activePhoneId);
        c.connectionInfo.put('tokenSource', hasActiveToken ? 'Configured' : 'Not set');
        c.connectionInfo.put('phoneIdSource', String.isNotBlank(activePhoneId) ? 'Configured' : 'Not set');
        c.connectionInfo.put('secretSource', String.isNotBlank(appSecret) ? 'Configured' : 'Not set');
        c.connectionInfo.put('verifySource', String.isNotBlank(verifyToken) ? 'Configured' : 'Not set');
        c.connectionInfo.put('hasToken', hasActiveToken);
        c.connectionInfo.put('tokenPreview', String.isNotBlank(activeToken) ? maskSecret(activeToken) : (hasActiveToken ? 'Stored in Named Credential' : '(blank)'));
        c.connectionInfo.put('hasSecret', String.isNotBlank(appSecret));
        c.connectionInfo.put('verifyToken', verifyToken);

        WhatsAppUtils.getCredentialsByKey();
        for (WhatsApp_Meta_Profile__mdt p : [
            SELECT DeveloperName, MasterLabel, Account_Name__c, Display_Phone_Number__c, Meta_App_Id__c,
                   WABA_Id__c, Phone_Number_Id__c, Access_Token__c, App_Secret__c, Verify_Token__c,
                   Graph_API_Version__c, Notes__c
            FROM WhatsApp_Meta_Profile__mdt
            ORDER BY MasterLabel ASC
        ]) {
            String profTok = WhatsAppUtils.resolveProfileAccessToken(p);
            String profSec = WhatsAppUtils.resolveProfileAppSecret(p);
            String profVer = WhatsAppUtils.resolveProfileVerifyToken(p);
            c.profiles.add(new Map<String, Object>{
                'developerName' => p.DeveloperName,
                'label' => p.MasterLabel,
                'accountName' => String.isNotBlank(p.Account_Name__c) ? p.Account_Name__c : p.MasterLabel,
                'displayPhoneNumber' => p.Display_Phone_Number__c,
                'appId' => p.Meta_App_Id__c,
                'wabaId' => p.WABA_Id__c,
                'phoneId' => p.Phone_Number_Id__c,
                'verifyToken' => profVer,
                'apiVersion' => String.isNotBlank(p.Graph_API_Version__c) ? p.Graph_API_Version__c : WhatsAppUtils.DEFAULT_API_VERSION,
                'notes' => p.Notes__c,
                'hasToken' => String.isNotBlank(profTok),
                'tokenPreview' => maskSecret(profTok),
                'hasSecret' => String.isNotBlank(profSec),
                'isActive' => (w != null && w.Active_Profile__c == p.DeveloperName)
            });
        }

        String callbackUrl = '/Whatsapp/services/apexrest/whatsapp/webhooks/v1';
        try {
            List<Site> sites = [
                SELECT Id, Name, Status, GuestUserId, GuestUser.Name, GuestUser.IsActive
                FROM Site WHERE Name = 'Whatsapp' LIMIT 1
            ];
            if (!sites.isEmpty()) {
                Site st = sites[0];
                c.connectionInfo.put('siteName', st.Name);
                c.connectionInfo.put('siteStatus', st.Status);
                c.connectionInfo.put('guestUserName', st.GuestUser != null ? st.GuestUser.Name : null);
                c.connectionInfo.put('guestActive', st.GuestUser != null && st.GuestUser.IsActive);

                List<SiteDetail> details = [SELECT SecureUrl FROM SiteDetail WHERE DurableId = :st.Id LIMIT 1];
                if (!details.isEmpty() && String.isNotBlank(details[0].SecureUrl)) {
                    String base = details[0].SecureUrl.removeEnd('/');
                    callbackUrl = base + '/services/apexrest/whatsapp/webhooks/v1';
                }
                if (st.GuestUserId != null) {
                    Integer psCount = [
                        SELECT COUNT() FROM PermissionSetAssignment
                        WHERE AssigneeId = :st.GuestUserId
                          AND PermissionSet.Name = 'WhatsApp_Intake_Guest_Access'
                    ];
                    c.connectionInfo.put('hasGuestPerm', psCount > 0);
                }
            }
        } catch (Exception e) {
            c.connectionInfo.put('siteError', e.getMessage());
        }
        c.webhookUrl = callbackUrl;
        c.connectionInfo.put('callbackUrl', callbackUrl);

        try {
            List<User> peRunner = [
                SELECT Id, Name, Username, IsActive
                FROM User WHERE Username LIKE 'sathish.s@quadrobay.com%' AND IsActive = true LIMIT 1
            ];
            c.connectionInfo.put('runnerFound', !peRunner.isEmpty());
            if (!peRunner.isEmpty()) c.connectionInfo.put('runnerName', peRunner[0].Name + ' (' + peRunner[0].Username + ')');
        } catch (Exception ignored) {}
    }

    private static void loadRetryJob(Config c) {
        List<CronTrigger> jobs = [
            SELECT Id, State, NextFireTime, PreviousFireTime, CronExpression
            FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME LIMIT 1
        ];
        c.retryJob.put('scheduled', !jobs.isEmpty());
        if (!jobs.isEmpty()) {
            c.retryJob.put('state', jobs[0].State);
            c.retryJob.put('nextRun', jobs[0].NextFireTime);
            c.retryJob.put('lastRun', jobs[0].PreviousFireTime);
            c.retryJob.put('cron', jobs[0].CronExpression);
        }
        c.retryJob.put('wantedCron', IntakeRouter.hourlyCron(IntakeRouter.getSettings().retryRunMinute));
    }

    private static void loadUsers(Config c, Intake_Setting__mdt s) {
        Set<String> domains = new Set<String>();
        String rawDomains = s == null ? null : s.Acknowledgement_Domains__c;
        if (String.isNotBlank(rawDomains)) {
            for (String d : rawDomains.split('[,;\\s]+')) {
                String clean = d.trim().toLowerCase().removeStart('@');
                if (clean != '') domains.add(clean);
            }
        }
        if (domains.isEmpty()) domains.add('quadrobay.com');

        List<User> matchedUsers = new List<User>();
        Map<String, Integer> digitCounts = new Map<String, Integer>();
        for (User u : [
            SELECT Id, Name, Email, Profile.Name, MobilePhone, Phone
            FROM User
            WHERE IsActive = true AND UserType = 'Standard' AND Email != null
            ORDER BY Name ASC
            LIMIT 1000
        ]) {
            String dom = u.Email.contains('@') ? u.Email.substringAfterLast('@').trim().toLowerCase() : '';
            if (!domains.contains(dom)) continue;
            matchedUsers.add(u);
            String mDig = AiJson.digitsOnly(u.MobilePhone);
            String pDig = AiJson.digitsOnly(u.Phone);
            String chosen = String.isNotBlank(mDig) ? mDig : pDig;
            if (chosen != null) {
                digitCounts.put(chosen, (digitCounts.containsKey(chosen) ? digitCounts.get(chosen) : 0) + 1);
            }
        }

        for (User u : matchedUsers) {
            UserEntry row = new UserEntry();
            row.id = u.Id;
            row.name = u.Name;
            row.email = u.Email;
            row.profileName = u.Profile != null ? u.Profile.Name : '';
            row.mobilePhone = u.MobilePhone;
            row.phone = u.Phone;
            String mDig = AiJson.digitsOnly(u.MobilePhone);
            String pDig = AiJson.digitsOnly(u.Phone);
            row.digits = String.isNotBlank(mDig) ? mDig : pDig;
            if (String.isBlank(row.digits)) {
                row.status = 'Missing';
                row.statusDetail = 'No 10-digit Mobile or Phone number';
            } else if (digitCounts.get(row.digits) > 1) {
                row.status = 'Duplicate';
                row.statusDetail = 'Another internal user shares ' + row.digits;
            } else {
                row.status = 'Ready';
                row.statusDetail = 'Matched on ' + row.digits;
            }
            c.users.add(row);
        }
    }

    private static void loadMyPhone(Config c) {
        List<User> me = [SELECT MobilePhone, Phone FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
        if (!me.isEmpty()) {
            c.myPhone = String.isNotBlank(me[0].MobilePhone) ? me[0].MobilePhone : me[0].Phone;
        }
    }

    private static void loadActivity(Config c) {
        for (AggregateResult r : [
            SELECT Status__c st, COUNT(Id) n FROM Service__c
            WHERE Source_Channel__c = :WhatsAppWebhook.CHANNEL AND CreatedDate = LAST_N_DAYS:7
            GROUP BY Status__c
        ]) {
            c.activity.add(new Map<String, Object>{ 'status' => r.get('st'), 'count' => r.get('n') });
        }
        c.submissionsPage = getSubmissions(1, 15, 'All');
        c.recentSubmissions = c.submissionsPage.rows;
        for (Error_Log__c e : [
            SELECT Id, Name, Class_Name__c, Method_Name__c, Error_Message__c, CreatedDate
            FROM Error_Log__c
            WHERE Class_Name__c IN (
                'WhatsAppUtils', 'WhatsAppWebhook', 'WhatsAppMediaDownloadQueueable',
                'WhatsAppIntakeEventTrigger', 'IntakeRouter', 'IntakeProcessor'
            )
            ORDER BY CreatedDate DESC
            LIMIT 12
        ]) {
            c.errors.add(new Map<String, Object>{
                'id' => e.Id,
                'name' => e.Name,
                'where' => e.Class_Name__c + '.' + e.Method_Name__c,
                'message' => e.Error_Message__c,
                'when' => e.CreatedDate
            });
        }
    }

    @AuraEnabled
    public static SubmissionPage getSubmissions(Integer pageNumber, Integer pageSize, String statusFilter) {
        SubmissionPage page = new SubmissionPage();
        Integer size = (pageSize == null || pageSize < 5) ? 15 : Math.min(pageSize, 50);
        String filter = String.isBlank(statusFilter) ? 'All' : statusFilter.trim();

        Integer allTotal = 0;
        for (AggregateResult r : [
            SELECT Status__c st, COUNT(Id) n FROM Service__c
            WHERE Source_Channel__c = :WhatsAppWebhook.CHANNEL
            GROUP BY Status__c
        ]) {
            String st = (String) r.get('st');
            Integer cnt = (Integer) r.get('n');
            if (String.isNotBlank(st)) page.statusCounts.put(st, cnt);
            allTotal += cnt;
        }
        page.statusCounts.put('All', allTotal);

        Integer total = filter == 'All'
            ? allTotal
            : (page.statusCounts.containsKey(filter) ? page.statusCounts.get(filter) : 0);

        Integer maxOffsetRows = Math.min(total, 2000 + size);
        Integer totalPages = total <= 0 ? 1 : (Integer) Math.ceil((Decimal) total / size);
        Integer safePage = (pageNumber == null || pageNumber < 1) ? 1 : Math.min(pageNumber, totalPages);
        Integer off = (safePage - 1) * size;
        if (off > 2000) {
            off = 2000;
            safePage = (off / size) + 1;
        }

        page.pageSize = size;
        page.statusFilter = filter;
        page.totalRecords = total;
        page.totalPages = totalPages;
        page.pageNumber = safePage;

        if (total == 0 || maxOffsetRows == 0) return page;

        List<Service__c> svcs = filter == 'All'
            ? [
                SELECT Id, Name, Status__c, Detected_Type__c, Retry_Count__c, whatsappfrom__c, Owner.Name,
                       Account__c, Account__r.Name, Opportunity__c, Opportunity__r.Name,
                       Status_Message__c, CreatedDate
                FROM Service__c
                WHERE Source_Channel__c = :WhatsAppWebhook.CHANNEL
                ORDER BY CreatedDate DESC, Id DESC
                LIMIT :size OFFSET :off
            ]
            : [
                SELECT Id, Name, Status__c, Detected_Type__c, Retry_Count__c, whatsappfrom__c, Owner.Name,
                       Account__c, Account__r.Name, Opportunity__c, Opportunity__r.Name,
                       Status_Message__c, CreatedDate
                FROM Service__c
                WHERE Source_Channel__c = :WhatsAppWebhook.CHANNEL AND Status__c = :filter
                ORDER BY CreatedDate DESC, Id DESC
                LIMIT :size OFFSET :off
            ];

        for (Service__c svc : svcs) {
            page.rows.add(toSubmissionRow(svc));
        }
        return page;
    }

    private static Map<String, Object> toSubmissionRow(Service__c svc) {
        Map<String, String> issue = summarizeIssue(svc);
        return new Map<String, Object>{
            'id' => svc.Id,
            'name' => svc.Name,
            'status' => svc.Status__c,
            'detectedType' => svc.Detected_Type__c,
            'retryCount' => svc.Retry_Count__c == null ? 0 : svc.Retry_Count__c.intValue(),
            'senderPhone' => svc.whatsappfrom__c,
            'ownerName' => svc.Owner != null ? svc.Owner.Name : null,
            'accountId' => svc.Account__c,
            'accountName' => svc.Account__r != null ? svc.Account__r.Name : null,
            'opportunityId' => svc.Opportunity__c,
            'opportunityName' => svc.Opportunity__r != null ? svc.Opportunity__r.Name : null,
            'message' => svc.Status_Message__c,
            'issueTitle' => issue.get('title'),
            'issueDetail' => issue.get('detail'),
            'issueSeverity' => issue.get('severity'),
            'createdDate' => svc.CreatedDate
        };
    }

    @TestVisible
    private static Map<String, String> summarizeIssue(Service__c svc) {
        String st = svc.Status__c == null ? '' : svc.Status__c.trim();
        String msg = svc.Status_Message__c == null ? '' : svc.Status_Message__c.trim();
        String lower = msg.toLowerCase();
        String title;
        String severity = 'pending';
        String fallbackDetail;

        if (st == 'Rejected') {
            severity = 'error';
            fallbackDetail = 'Submission did not meet intake rules; nothing was created.';
            if (lower.contains('stopped manually')) title = 'Issue: Stopped manually by admin';
            else if (lower.contains('password-protected')) title = 'Issue: Password-protected PDF';
            else if (lower.contains('not a supported file type')) title = 'Issue: Unsupported file type';
            else if (lower.contains('old word format')) title = 'Issue: Unsupported legacy .doc format';
            else if (lower.contains('larger than')) title = 'Issue: File exceeds max size limit';
            else if (lower.contains('no email, phone')) title = 'Issue: Missing contact details (email / phone / LinkedIn)';
            else if (lower.contains('no company name')) title = 'Issue: Missing company name in Job Description';
            else if (lower.contains('too short')) title = 'Issue: Message text too short or no attachment';
            else if (lower.contains('empty') || lower.contains('unreadable') || lower.contains('not readable')) title = 'Issue: Empty or unreadable file content';
            else if (lower.contains('not a resume or a job description')) title = 'Issue: Not a Resume or Job Description';
            else title = 'Issue: Rejected during validation';
        } else if (st == 'Duplicate') {
            severity = 'warn';
            fallbackDetail = 'Matched an existing submission or record; nothing new was created.';
            if (lower.contains('exact file was already uploaded')) title = 'Duplicate: Exact same file already uploaded';
            else if (lower.contains('already exists')) title = 'Duplicate: Matching record already exists';
            else title = 'Duplicate: Already submitted previously';
        } else if (st == 'Failed') {
            severity = 'error';
            fallbackDetail = 'An error occurred while reading or saving this submission.';
            Integer retries = svc.Retry_Count__c == null ? 0 : svc.Retry_Count__c.intValue();
            String retryTag = retries > 0 ? ' (Retries: ' + retries + ')' : '';
            if (lower.contains('insufficient privileges')) title = 'Failure: Missing AI permission / privilege' + retryTag;
            else if (lower.contains('could not be processed') || lower.contains('unhandled provider error')) title = 'Failure: Corrupted / locked file or AI read error' + retryTag;
            else if (lower.contains('no file was found')) title = 'Failure: Attachment missing on intake record' + retryTag;
            else title = 'Failure: Processing error' + retryTag;
        } else if (st == 'Completed') {
            severity = 'ok';
            fallbackDetail = 'Processed and saved in Salesforce.';
            if (lower.contains('created candidate')) title = 'No issue — Created Candidate';
            else if (lower.contains('updated existing candidate')) title = 'No issue — Updated Candidate';
            else if (lower.contains('created opportunity')) title = 'No issue — Created Opportunity';
            else if (lower.contains('updated open opportunity')) title = 'No issue — Updated Opportunity';
            else title = 'No issue — Processed successfully';
        } else if (st == 'Queued') {
            severity = 'pending';
            fallbackDetail = 'Identified and queued for Salesforce record creation.';
            title = 'In progress — Queued for record creation';
        } else if (st == 'New') {
            severity = 'pending';
            fallbackDetail = 'Waiting for AI classification (or arrived while intake was paused / queue delayed).';
            title = 'Pending — Waiting for classification';
        } else {
            title = st;
            fallbackDetail = '';
        }

        return new Map<String, String>{
            'title' => title,
            'detail' => String.isNotBlank(msg) ? msg : fallbackDetail,
            'severity' => severity
        };
    }

    private static List<Check> buildChecks(Intake_Setting__mdt s, WhatsApp_Setting__mdt w, Config c) {
        List<Check> out = new List<Check>();
        Boolean waOn = w == null || w.WhatsApp_Enabled__c != false;
        Boolean pipeOn = s == null || s.Enabled__c != false;

        out.add(waOn
            ? new Check('ok', 'WhatsApp ingestion is on', 'Inbound webhook messages are accepted and queued.', null)
            : new Check('warning', 'WhatsApp ingestion is paused', 'Switch WhatsApp ingestion back on under On / off when ready.', null));

        if (!pipeOn) {
            out.add(new Check('warning', 'Shared intake pipeline is off', 'AI classification is paused across Email, WhatsApp, and UI Upload.', null));
        }

        Boolean hasCreds = c.connectionInfo.get('hasToken') == true
            && String.isNotBlank((String) c.connectionInfo.get('phoneId'))
            && c.connectionInfo.get('hasSecret') == true;
        out.add(hasCreds
            ? new Check('ok', 'Facebook / Meta account configured (' + c.connectionInfo.get('accountLabel') + ')', 'Phone ID, Access Token, and App Secret are ready.', null)
            : new Check('error', 'Meta credentials missing', 'Configure Phone Number ID, Access Token, and App Secret under Facebook / Meta account.', null));

        String siteStatus = (String) c.connectionInfo.get('siteStatus');
        if (String.isNotBlank(siteStatus)) {
            Boolean siteOk = siteStatus == 'Active' && c.connectionInfo.get('hasGuestPerm') == true;
            out.add(siteOk
                ? new Check('ok', 'Webhook site & guest access active', 'Public site "Whatsapp" is Active with WhatsApp_Intake_Guest_Access assigned.', null)
                : new Check('error', 'Webhook site or guest access needs attention', 'Site status: ' + siteStatus + '. Ensure Site is Active and WhatsApp_Intake_Guest_Access is assigned.', '/lightning/setup/CustomDomain/home'));
        }

        Integer readyUsers = 0;
        for (UserEntry u : c.users) if (u.status == 'Ready') readyUsers++;
        out.add(readyUsers > 0
            ? new Check('ok', readyUsers + ' internal user(s) registered for WhatsApp', 'Active domain users with valid phone numbers can submit resumes and JDs.', null)
            : new Check('warning', 'No internal users have a WhatsApp number', 'Add MobilePhone numbers under Authorized senders.', null));

        Boolean waRetry = IntakeRouter.getSettings().retryChannels.contains(WhatsAppWebhook.CHANNEL);
        Boolean scheduled = c.retryJob.get('scheduled') == true;
        out.add(scheduled && waRetry
            ? new Check('ok', 'Hourly retry job active for WhatsApp', 'Temporary AI or download failures retry automatically.', null)
            : new Check('warning', 'WhatsApp automatic retries need setup', !scheduled ? 'Hourly retry job is not scheduled.' : 'Add WhatsApp under Automatic retries.', null));

        return out;
    }

    // =====================================================================
    // Saving Custom Metadata settings (Metadata.Operations)
    // =====================================================================

    /** Saves changes across WhatsApp_Setting.Default and/or Intake_Setting.Default in a single atomic deployment. */
    @AuraEnabled
    public static String saveAll(
        Map<String, Object> waChanges,
        Map<String, Object> settingChanges,
        Map<String, Object> waOriginal,
        Map<String, Object> settingOriginal,
        String section
    ) {
        requireEdit();
        Boolean hasWa = waChanges != null && !waChanges.isEmpty();
        Boolean hasSet = settingChanges != null && !settingChanges.isEmpty();
        if (!hasWa && !hasSet) throw error('Nothing was changed.');
        blockWhileApplying();

        Intake_Setting__mdt s = Intake_Setting__mdt.getInstance('Default');
        WhatsApp_Setting__mdt w = queryWhatsAppSetting();
        Map<String, Field> waDefs = new Map<String, Field>();
        Map<String, Field> setDefs = new Map<String, Field>();
        for (Field x : buildFields(s, w)) {
            if (x.record == 'whatsapp') waDefs.put(x.apiName, x);
            else if (x.record == 'setting') setDefs.put(x.apiName, x);
        }

        List<String> problems = new List<String>();
        Map<String, Object> cleanWa = prepareChanges(waChanges, waOriginal, w, waDefs, problems);
        Map<String, Object> cleanSet = prepareChanges(settingChanges, settingOriginal, s, setDefs, problems);
        if (!problems.isEmpty()) throw error(String.join(problems, ' '));
        if (cleanWa.isEmpty() && cleanSet.isEmpty()) throw error('Nothing was changed.');

        List<Metadata.Metadata> records = new List<Metadata.Metadata>();
        List<Intake_Config_Change__c> log = new List<Intake_Config_Change__c>();
        String groupId = newGroupId();
        String secLabel = 'WhatsApp: ' + (String.isBlank(section) ? 'General' : section);

        if (!cleanWa.isEmpty()) {
            appendLogs(log, groupId, secLabel, WA_RECORD, w, waDefs, cleanWa);
            Map<String, Object> credWa = new Map<String, Object>();
            Map<String, Object> metaWa = new Map<String, Object>();
            for (String api : cleanWa.keySet()) {
                if (SECRET_CRED_FIELDS.contains(api)) credWa.put(api, cleanWa.get(api));
                else metaWa.put(api, cleanWa.get(api));
            }
            if (!credWa.isEmpty()) {
                saveActiveCredentials(credWa);
            }
            if (!metaWa.isEmpty()) {
                records.add(recordFor(WA_RECORD, w, WhatsApp_Setting__mdt.SObjectType, metaWa));
            }
        }
        if (!cleanSet.isEmpty()) {
            records.add(recordFor(SETTING_RECORD, s, Intake_Setting__mdt.SObjectType, cleanSet));
            appendLogs(log, groupId, secLabel, SETTING_RECORD, s, setDefs, cleanSet);
        }
        deploy(records, log);
        return groupId;
    }

    private static void saveActiveCredentials(Map<String, Object> credWa) {
        String tok = credWa.containsKey('Access_Token__c')
            ? (String) credWa.get('Access_Token__c')
            : WhatsAppUtils.resolveAccessToken();
        String sec = credWa.containsKey('App_Secret__c')
            ? (String) credWa.get('App_Secret__c')
            : WhatsAppUtils.resolveAppSecret();
        String ver = credWa.containsKey('Verify_Token__c')
            ? (String) credWa.get('Verify_Token__c')
            : WhatsAppUtils.resolveVerifyToken();
        WhatsAppUtils.upsertCredential(WhatsAppUtils.CREDENTIAL_DEFAULT_KEY, tok, sec, ver);
    }

    private static Object currentFieldValue(SObject current, Field def) {
        if (def != null && def.record == 'whatsapp' && SECRET_CRED_FIELDS.contains(def.apiName)) {
            if (def.apiName == 'Access_Token__c') return WhatsAppUtils.resolveAccessToken();
            if (def.apiName == 'App_Secret__c') return WhatsAppUtils.resolveAppSecret();
            return WhatsAppUtils.resolveVerifyToken();
        }
        return current == null ? null : current.get(def.apiName);
    }

    @AuraEnabled
    public static String saveFields(String record, Map<String, Object> changes, Map<String, Object> original, String section) {
        if (record == 'whatsapp') return saveAll(changes, null, original, null, section);
        if (record == 'setting') return saveAll(null, changes, null, original, section);
        throw error('Unknown settings record.');
    }

    private static Map<String, Object> prepareChanges(
        Map<String, Object> changes,
        Map<String, Object> original,
        SObject current,
        Map<String, Field> defs,
        List<String> problems
    ) {
        Map<String, Object> clean = new Map<String, Object>();
        if (changes == null || changes.isEmpty()) return clean;
        for (String api : changes.keySet()) {
            Field def = defs.get(api);
            if (def == null) throw error('This setting cannot be changed here: ' + api);
            Object incoming = changes.get(api);
            if (def.kind == 'secret' && String.valueOf(incoming) == SECRET_SENTINEL) continue;

            Object now = currentFieldValue(current, def);
            if (def.kind != 'secret' && original != null && original.containsKey(api) && !sameValue(original.get(api), now)) {
                throw error('"' + def.label + '" was changed by someone else since you opened this page. Please refresh and try again.');
            }
            String problem = validate(def, incoming);
            if (problem != null) problems.add(problem);
            else clean.put(api, normalise(def, incoming));
        }
        for (String api : new List<String>(clean.keySet())) {
            Field def = defs.get(api);
            if (sameValue(clean.get(api), currentFieldValue(current, def))) clean.remove(api);
        }
        return clean;
    }

    private static void appendLogs(
        List<Intake_Config_Change__c> log,
        String groupId,
        String secLabel,
        String fullName,
        SObject current,
        Map<String, Field> defs,
        Map<String, Object> clean
    ) {
        for (String api : clean.keySet()) {
            Field def = defs.get(api);
            Object oldVal = currentFieldValue(current, def);
            String oldDisp = def.kind == 'secret'
                ? maskSecret((String) oldVal)
                : display(oldVal);
            String newDisp = def.kind == 'secret'
                ? maskSecret((String) clean.get(api))
                : display(clean.get(api));
            log.add(change(groupId, secLabel, def.label, fullName + '.' + api, oldDisp, newDisp));
        }
    }

    @TestVisible
    private static String validate(Field def, Object raw) {
        String v = raw == null ? '' : String.valueOf(raw).trim();
        String name = '"' + def.label + '"';
        if (def.kind == 'number') {
            if (v == '') return null;
            Decimal d;
            try { d = Decimal.valueOf(v); } catch (Exception e) { return name + ' must be a whole number.'; }
            if (d != d.round(System.RoundingMode.DOWN)) return name + ' must be a whole number.';
            if (def.min != null && d < def.min) return name + ' must be at least ' + def.min + '.';
            if (def.max != null && d > def.max) return name + ' must be at most ' + def.max + '.';
        } else if (def.kind == 'domains') {
            for (String p : splitList(v)) {
                if (!Pattern.matches('^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$', p.toLowerCase().removeStart('@'))) {
                    return name + ': "' + p + '" is not a valid domain (example: quadrobay.com).';
                }
            }
        } else if (def.kind == 'choices') {
            Set<String> allowed = new Set<String>();
            for (Option o : def.options) allowed.add(o.value.toLowerCase());
            List<String> parts = splitList(v);
            if (parts.isEmpty() && def.apiName == 'Allowed_Extensions__c') return name + ': choose at least one file type.';
            for (String p : parts) if (!allowed.contains(p.toLowerCase())) return name + ': "' + p + '" is not allowed.';
        } else if (def.kind == 'text' || def.kind == 'longtext' || def.kind == 'secret') {
            if (def.max != null && v.length() > def.max) return name + ' is too long (at most ' + def.max.intValue() + ' characters).';
            if (v != '' && String.isNotBlank(def.requiredText) && !v.contains(def.requiredText)) {
                return name + ' must keep ' + def.requiredText + '.';
            }
            if (v != '' && def.apiName == 'Graph_API_Version__c' && !Pattern.matches('^v[0-9]{1,2}\\.[0-9]$', v)) {
                return name + ' must look like v20.0 or v21.0.';
            }
        }
        return null;
    }

    private static Object normalise(Field def, Object raw) {
        if (def.kind == 'toggle') return raw == true || String.valueOf(raw) == 'true';
        String v = raw == null ? '' : String.valueOf(raw).trim();
        if (def.kind == 'number') return v == '' ? null : (Object) Decimal.valueOf(v).setScale(0);
        if (def.kind == 'domains') {
            List<String> parts = new List<String>();
            for (String p : splitList(v)) parts.add(p.toLowerCase().removeStart('@'));
            return parts.isEmpty() ? null : String.join(parts, ',');
        }
        if (def.kind == 'choices') {
            List<String> parts = splitList(v);
            return parts.isEmpty() ? null : String.join(parts, ',');
        }
        return v == '' ? null : v;
    }

    // =====================================================================
    // User phone management, connection tests, retry job & restore
    // =====================================================================

    @AuraEnabled
    public static void updateUserPhone(Id userId, String mobilePhone) {
        requireEdit();
        if (userId == null) throw error('User is required.');
        List<User> us = [SELECT Id, Name, MobilePhone, Email FROM User WHERE Id = :userId LIMIT 1];
        if (us.isEmpty()) throw error('User not found.');
        String cleanPhone = String.isBlank(mobilePhone) ? null : mobilePhone.trim();
        if (cleanPhone != null && AiJson.digitsOnly(cleanPhone) == null) {
            throw error('Please enter a valid 10-digit mobile number (e.g. +91 9876543210).');
        }
        String before = us[0].MobilePhone;
        us[0].MobilePhone = cleanPhone;
        update us[0];

        Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Authorized senders',
            'MobilePhone (' + us[0].Name + ')', 'User.MobilePhone.' + us[0].Id,
            display(before), display(cleanPhone));
        log.Status__c = 'Applied';
        insert log;
    }

    @AuraEnabled
    public static void stopSubmission(Id serviceId) {
        requireEdit();
        if (serviceId == null) throw error('Submission Id is required.');
        List<Service__c> svcs = [
            SELECT Id, Name, Status__c FROM Service__c
            WHERE Id = :serviceId AND Source_Channel__c = :WhatsAppWebhook.CHANNEL
            LIMIT 1
        ];
        if (svcs.isEmpty()) throw error('WhatsApp submission not found.');
        Service__c svc = svcs[0];
        if (svc.Status__c != 'New' && svc.Status__c != 'Queued') {
            throw error('Only New or Queued submissions can be stopped (current status: ' + svc.Status__c + ').');
        }
        String prevStatus = svc.Status__c;
        svc.Status__c = 'Rejected';
        svc.Acknowledged__c = true;
        svc.Status_Message__c = 'Stopped manually by ' + UserInfo.getName() + ' from WhatsApp Configuration.';
        update svc;

        Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Activity',
            'Stopped submission (' + svc.Name + ')', 'Service__c.' + svc.Id,
            prevStatus, 'Rejected');
        log.Status__c = 'Applied';
        insert log;
    }

    @AuraEnabled
    public static Map<String, Object> testMetaConnection() {
        requireEdit();
        return WhatsAppUtils.verifyConnection();
    }

    @AuraEnabled
    public static Map<String, Object> verifyDraftMetaConnection(String phoneId, String accessToken, String apiVersion, String appId) {
        requireEdit();
        return WhatsAppUtils.verifyConnectionWith(phoneId, accessToken, apiVersion, appId);
    }

    @AuraEnabled
    public static Map<String, Object> fetchWabaAccountDetails(String wabaId, String accessToken, String apiVersion) {
        requireEdit();
        return WhatsAppUtils.fetchWabaDetails(wabaId, accessToken, apiVersion);
    }

    // ---- Option A: In-Salesforce Meta Graph API Console ----

    @AuraEnabled
    public static Map<String, Object> inspectMetaToken(String accessToken, String appId, String appSecret, String apiVersion) {
        requireEdit();
        return WhatsAppUtils.inspectMetaToken(accessToken, appId, appSecret, apiVersion);
    }

    @AuraEnabled
    public static Map<String, Object> discoverMetaAssets(String accessToken, String apiVersion) {
        requireEdit();
        return WhatsAppUtils.discoverMetaAssets(accessToken, apiVersion);
    }

    @AuraEnabled
    public static Map<String, Object> checkAndSubscribeWaba(String wabaId, String accessToken, String apiVersion, Boolean subscribeNow) {
        requireEdit();
        return WhatsAppUtils.manageWabaSubscription(wabaId, accessToken, apiVersion, subscribeNow == true);
    }

    @AuraEnabled
    public static Map<String, Object> registerMetaWebhook(String appId, String appSecret, String callbackUrl, String verifyToken, String apiVersion) {
        requireEdit();
        String targetCallback = callbackUrl;
        if (String.isBlank(targetCallback)) {
            Config c = new Config();
            loadConnectionInfo(c, queryWhatsAppSetting());
            targetCallback = c.webhookUrl;
        }
        String activeVerify = WhatsAppUtils.resolveVerifyToken();
        String desiredVerify = String.isNotBlank(verifyToken) ? verifyToken.trim() : activeVerify;
        if (String.isNotBlank(desiredVerify) && desiredVerify != activeVerify) {
            throw error('Save your Webhook Verify Token first so Salesforce matches "' + desiredVerify + '" when Meta checks it.');
        }
        return WhatsAppUtils.registerMetaWebhook(appId, appSecret, targetCallback, desiredVerify, apiVersion);
    }

    // ---- Option B: Sign in with Facebook OAuth inside Salesforce ----

    /** Public Site Apex REST callback URL avoids Lightning <-> Visualforce redirect drops. */
    public static String resolveOAuthRedirectUri() {
        String siteBase = WhatsAppUtils.resolveWhatsappSiteBaseUrl();
        if (String.isNotBlank(siteBase)) {
            return siteBase + '/services/apexrest/whatsapp/oauth/v1';
        }
        return System.Url.getOrgDomainUrl().toExternalForm() + '/apex/MetaOAuthCallback';
    }

    /** Direct SOQL lookup for the current user's OAuth session (avoids hierarchy custom-setting cache staleness across Lightning and Visualforce). */
    public static WhatsApp_OAuth_Session__c queryOAuthSession() {
        List<WhatsApp_OAuth_Session__c> rows = [
            SELECT Id, SetupOwnerId, State_Nonce__c, Meta_App_Id__c, App_Secret__c,
                   Graph_API_Version__c, Redirect_Uri__c,
                   Access_Token_1__c, Access_Token_2__c, Access_Token_3__c, Error_Message__c
            FROM WhatsApp_OAuth_Session__c
            WHERE SetupOwnerId = :UserInfo.getUserId()
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    @AuraEnabled
    public static Map<String, Object> startMetaOAuth(String appId, String appSecretDraft, String apiVersion) {
        requireEdit();
        String savedAppId = WhatsAppUtils.resolveAppId();
        String effectiveAppId = String.isNotBlank(appId) ? appId.trim() : savedAppId;
        if (String.isBlank(effectiveAppId)) {
            throw error('Enter your Meta App ID first so Facebook knows which App to authorize.');
        }
        String effectiveSecret = String.isNotBlank(appSecretDraft)
            ? appSecretDraft.trim()
            : ((savedAppId == null || effectiveAppId == savedAppId) ? WhatsAppUtils.resolveAppSecret() : null);
        if (String.isBlank(effectiveSecret)) {
            throw error('Enter the Meta App Secret for App ID ' + effectiveAppId + ' before starting Facebook OAuth login.');
        }
        String ver = String.isNotBlank(apiVersion) ? apiVersion.trim() : WhatsAppUtils.resolveApiVersion();
        String redirectUri = resolveOAuthRedirectUri();
        String nonce = EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(32);

        WhatsApp_OAuth_Session__c sess = queryOAuthSession();
        if (sess == null) {
            sess = new WhatsApp_OAuth_Session__c(SetupOwnerId = UserInfo.getUserId());
        }
        sess.State_Nonce__c = nonce;
        sess.Meta_App_Id__c = effectiveAppId;
        sess.App_Secret__c = effectiveSecret;
        sess.Graph_API_Version__c = ver;
        sess.Redirect_Uri__c = redirectUri;
        sess.Access_Token_1__c = null;
        sess.Access_Token_2__c = null;
        sess.Access_Token_3__c = null;
        sess.Error_Message__c = null;
        upsert sess;

        String authUrl = 'https://www.facebook.com/' + EncodingUtil.urlEncode(ver, 'UTF-8')
            + '/dialog/oauth?client_id=' + EncodingUtil.urlEncode(effectiveAppId, 'UTF-8')
            + '&redirect_uri=' + EncodingUtil.urlEncode(redirectUri, 'UTF-8')
            + '&state=' + EncodingUtil.urlEncode(nonce, 'UTF-8')
            + '&scope=' + EncodingUtil.urlEncode('whatsapp_business_messaging,whatsapp_business_management,business_management', 'UTF-8')
            + '&response_type=code';

        return new Map<String, Object>{
            'authUrl' => authUrl,
            'redirectUri' => redirectUri,
            'nonce' => nonce
        };
    }

    @AuraEnabled
    public static Map<String, Object> completeMetaOAuth(String nonce) {
        requireEdit();
        WhatsApp_OAuth_Session__c sess = queryOAuthSession();
        if (sess == null || sess.Id == null || sess.State_Nonce__c != nonce) {
            return new Map<String, Object>{ 'ok' => false, 'pending' => false, 'error' => 'OAuth session expired or not found.' };
        }
        if (String.isNotBlank(sess.Error_Message__c)) {
            String err = sess.Error_Message__c;
            delete sess;
            return new Map<String, Object>{ 'ok' => false, 'pending' => false, 'error' => err };
        }
        String tok = (sess.Access_Token_1__c == null ? '' : sess.Access_Token_1__c)
            + (sess.Access_Token_2__c == null ? '' : sess.Access_Token_2__c)
            + (sess.Access_Token_3__c == null ? '' : sess.Access_Token_3__c);
        if (String.isBlank(tok)) {
            return new Map<String, Object>{ 'ok' => false, 'pending' => true };
        }
        String appId = sess.Meta_App_Id__c;
        String appSecret = String.isNotBlank(sess.App_Secret__c) ? sess.App_Secret__c : WhatsAppUtils.resolveAppSecret();
        String ver = sess.Graph_API_Version__c;

        // Callouts must run before deleting the OAuth session record in the same transaction
        Map<String, Object> tokInfo = WhatsAppUtils.inspectMetaToken(tok, appId, appSecret, ver);
        String resolvedAppId = String.isNotBlank(appId) ? appId : (tokInfo != null && tokInfo.get('appId') != null ? String.valueOf(tokInfo.get('appId')) : null);
        String resolvedVer = WhatsAppUtils.validGraphVersion(tokInfo != null ? (String) tokInfo.get('apiVersion') : null);
        if (resolvedVer == null) resolvedVer = ver;

        Map<String, Object> assets = WhatsAppUtils.discoverMetaAssets(tok, resolvedVer);
        String assetVer = WhatsAppUtils.validGraphVersion(assets != null ? (String) assets.get('apiVersion') : null);
        if (assetVer != null) resolvedVer = assetVer;

        String appName = tokInfo != null && tokInfo.get('application') != null ? String.valueOf(tokInfo.get('application')) : null;
        String verifyTok = WhatsAppUtils.resolveVerifyToken();
        if (String.isBlank(verifyTok)) {
            verifyTok = 'qb_wa_' + newGroupId();
        }

        delete sess;

        return new Map<String, Object>{
            'ok' => true,
            'pending' => false,
            'accessToken' => tok,
            'appId' => resolvedAppId,
            'appName' => appName,
            'apiVersion' => resolvedVer,
            'suggestedVerifyToken' => verifyTok,
            'tokenInfo' => tokInfo,
            'assets' => assets
        };
    }

    /** Clears all active Meta account credentials so the org returns cleanly to an unconfigured state. */
    @AuraEnabled
    public static String disconnectMetaAccount() {
        requireEdit();
        blockWhileApplying();
        WhatsAppUtils.clearCredential(WhatsAppUtils.CREDENTIAL_DEFAULT_KEY);
        WhatsApp_Setting__mdt curSet = queryWhatsAppSetting();
        Map<String, Object> clears = new Map<String, Object>{
            'Active_Profile__c' => null,
            'Account_Label__c' => null,
            'Display_Phone_Number__c' => null,
            'Meta_App_Id__c' => null,
            'WABA_Id__c' => null,
            'Phone_Number_Id__c' => null,
            'Access_Token__c' => null,
            'App_Secret__c' => null,
            'Verify_Token__c' => null,
            'Graph_API_Version__c' => null
        };
        String groupId = newGroupId();
        List<Metadata.Metadata> records = new List<Metadata.Metadata>{
            recordFor(WA_RECORD, curSet, WhatsApp_Setting__mdt.SObjectType, clears)
        };
        List<Intake_Config_Change__c> logs = new List<Intake_Config_Change__c>{
            change(groupId, 'WhatsApp: Facebook / Meta account',
                'Disconnected Meta account', WA_RECORD + '.Account_Label__c',
                display(curSet?.Account_Label__c), 'Not Connected')
        };
        deploy(records, logs);
        return groupId;
    }

    // ---- Saved Multi-Account Profiles & 1-Click Switching ----

    @AuraEnabled
    public static String saveCurrentAsProfile(String profileLabel, String notes) {
        requireEdit();
        blockWhileApplying();
        if (String.isBlank(profileLabel)) throw error('Enter a profile name (for example, Sandbox Test or Production).');

        WhatsApp_Setting__mdt w = queryWhatsAppSetting();
        Map<String, Object> data = new Map<String, Object>{
            'Account_Name__c' => profileLabel.trim(),
            'Display_Phone_Number__c' => w != null && String.isNotBlank(w.Display_Phone_Number__c) ? w.Display_Phone_Number__c.trim() : null,
            'Meta_App_Id__c' => WhatsAppUtils.resolveAppId(),
            'WABA_Id__c' => WhatsAppUtils.resolveWabaId(),
            'Phone_Number_Id__c' => WhatsAppUtils.resolvePhoneId(),
            'Access_Token__c' => WhatsAppUtils.resolveAccessToken(),
            'App_Secret__c' => WhatsAppUtils.resolveAppSecret(),
            'Verify_Token__c' => WhatsAppUtils.resolveVerifyToken(),
            'Graph_API_Version__c' => WhatsAppUtils.resolveApiVersion(),
            'Notes__c' => String.isBlank(notes) ? null : notes.trim().left(255)
        };
        return saveMetaProfile(null, data, true);
    }

    @AuraEnabled
    public static String saveMetaProfile(String developerName, Map<String, Object> profileData, Boolean activateNow) {
        requireEdit();
        blockWhileApplying();
        if (profileData == null) throw error('Profile details are required.');

        Object rawLabel = profileData.containsKey('Account_Name__c') && profileData.get('Account_Name__c') != null
            ? profileData.get('Account_Name__c')
            : profileData.get('Account_Label__c');
        String label = String.valueOf(rawLabel == null ? '' : rawLabel).trim();
        if (String.isBlank(label)) throw error('Account Name is required for the saved profile.');

        String apiVer = String.valueOf(profileData.get('Graph_API_Version__c') == null ? '' : profileData.get('Graph_API_Version__c')).trim();
        if (String.isNotBlank(apiVer) && !Pattern.matches('^v[0-9]{1,2}\\.[0-9]$', apiVer)) {
            throw error('Meta Graph API version must look like v20.0 or v21.0.');
        }

        String devName = String.isNotBlank(developerName) ? normalizeProfileDevName(developerName) : normalizeProfileDevName(label);
        List<WhatsApp_Meta_Profile__mdt> existing = [
            SELECT DeveloperName, MasterLabel, Account_Name__c, Display_Phone_Number__c, Meta_App_Id__c,
                   WABA_Id__c, Phone_Number_Id__c, Access_Token__c, App_Secret__c, Verify_Token__c,
                   Graph_API_Version__c, Notes__c
            FROM WhatsApp_Meta_Profile__mdt
            WHERE DeveloperName = :devName
            LIMIT 1
        ];
        WhatsApp_Meta_Profile__mdt curProf = existing.isEmpty() ? null : existing[0];

        String targetAppId = cleanOrNull(profileData.get('Meta_App_Id__c'), 60);
        String activeAppId = WhatsAppUtils.resolveAppId();
        String existingVerify = WhatsAppUtils.resolveProfileVerifyToken(curProf);
        String rawVerify = cleanOrNull(profileData.get('Verify_Token__c'), 255);
        String resolvedVerify = String.isNotBlank(rawVerify)
            ? rawVerify
            : (String.isNotBlank(existingVerify)
                ? existingVerify
                : ((targetAppId != null && targetAppId == activeAppId && String.isNotBlank(WhatsAppUtils.resolveVerifyToken()))
                    ? WhatsAppUtils.resolveVerifyToken()
                    : 'qb_wa_' + newGroupId()));

        String newTok = cleanOrNull(profileData.get('Access_Token__c'), 2000);
        String newSec = cleanOrNull(profileData.get('App_Secret__c'), 255);
        String resolvedTok = String.isNotBlank(newTok) ? newTok : WhatsAppUtils.resolveProfileAccessToken(curProf);
        String existingSecret = WhatsAppUtils.resolveProfileAppSecret(curProf);
        String inheritedSecret = String.isNotBlank(existingSecret)
            ? existingSecret
            : ((targetAppId != null && targetAppId == activeAppId) ? WhatsAppUtils.resolveAppSecret() : null);
        String resolvedSec = String.isNotBlank(newSec) ? newSec : inheritedSecret;

        // Store profile secrets in Protected Custom Setting (never in Custom Metadata XML)
        WhatsAppUtils.upsertCredential(WhatsAppUtils.profileCredentialKey(devName), resolvedTok, resolvedSec, resolvedVerify);
        if (activateNow == true) {
            WhatsAppUtils.upsertCredential(WhatsAppUtils.CREDENTIAL_DEFAULT_KEY, resolvedTok, resolvedSec, resolvedVerify);
        }

        Map<String, Object> profileChanges = new Map<String, Object>{
            'Account_Name__c' => label.left(100),
            'Display_Phone_Number__c' => cleanOrNull(profileData.get('Display_Phone_Number__c'), 40),
            'Meta_App_Id__c' => targetAppId,
            'WABA_Id__c' => cleanOrNull(profileData.get('WABA_Id__c'), 80),
            'Phone_Number_Id__c' => cleanOrNull(profileData.get('Phone_Number_Id__c'), 80),
            'Access_Token__c' => null,
            'App_Secret__c' => null,
            'Verify_Token__c' => null,
            'Graph_API_Version__c' => String.isBlank(apiVer) ? WhatsAppUtils.resolveApiVersion() : apiVer,
            'Notes__c' => cleanOrNull(profileData.get('Notes__c'), 255)
        };

        Metadata.CustomMetadata mdProf = recordFor(PROFILE_PREFIX + devName, curProf, WhatsApp_Meta_Profile__mdt.SObjectType, profileChanges);
        mdProf.label = label.left(40);

        String groupId = newGroupId();
        List<Metadata.Metadata> records = new List<Metadata.Metadata>{ mdProf };
        List<Intake_Config_Change__c> logs = new List<Intake_Config_Change__c>{
            change(groupId, 'WhatsApp: Facebook / Meta profiles',
                (curProf == null ? 'Saved profile (' : 'Updated profile (') + label + ')',
                PROFILE_PREFIX + devName,
                curProf == null ? '(new)' : curProf.Phone_Number_Id__c,
                String.valueOf(profileChanges.get('Phone_Number_Id__c') == null ? '(no Phone ID)' : profileChanges.get('Phone_Number_Id__c')))
        };

        if (activateNow == true) {
            WhatsApp_Setting__mdt curSet = queryWhatsAppSetting();
            Map<String, Object> activeChanges = buildActivationMap(devName, profileChanges);
            records.add(recordFor(WA_RECORD, curSet, WhatsApp_Setting__mdt.SObjectType, activeChanges));
            logs.add(change(groupId, 'WhatsApp: Facebook / Meta account',
                'Switched active Meta profile', WA_RECORD + '.Active_Profile__c',
                display(curSet?.Active_Profile__c), label + ' (' + devName + ')'));
        }

        deployDeferred(records, logs);
        return groupId;
    }

    @AuraEnabled
    public static String activateMetaProfile(String developerName) {
        requireEdit();
        blockWhileApplying();
        if (String.isBlank(developerName)) throw error('Choose a profile to activate.');

        List<WhatsApp_Meta_Profile__mdt> rows = [
            SELECT DeveloperName, MasterLabel, Account_Name__c, Display_Phone_Number__c, Meta_App_Id__c,
                   WABA_Id__c, Phone_Number_Id__c, Access_Token__c, App_Secret__c, Verify_Token__c,
                   Graph_API_Version__c
            FROM WhatsApp_Meta_Profile__mdt
            WHERE DeveloperName = :developerName.trim()
            LIMIT 1
        ];
        if (rows.isEmpty()) throw error('Saved profile "' + developerName + '" was not found.');
        WhatsApp_Meta_Profile__mdt p = rows[0];
        WhatsApp_Setting__mdt curSet = queryWhatsAppSetting();

        WhatsAppUtils.upsertCredential(
            WhatsAppUtils.CREDENTIAL_DEFAULT_KEY,
            WhatsAppUtils.resolveProfileAccessToken(p),
            WhatsAppUtils.resolveProfileAppSecret(p),
            WhatsAppUtils.resolveProfileVerifyToken(p)
        );

        Map<String, Object> profMap = new Map<String, Object>{
            'Account_Name__c' => String.isNotBlank(p.Account_Name__c) ? p.Account_Name__c : p.MasterLabel,
            'Display_Phone_Number__c' => p.Display_Phone_Number__c,
            'Meta_App_Id__c' => p.Meta_App_Id__c,
            'WABA_Id__c' => p.WABA_Id__c,
            'Phone_Number_Id__c' => p.Phone_Number_Id__c,
            'Graph_API_Version__c' => p.Graph_API_Version__c
        };
        Map<String, Object> activeChanges = buildActivationMap(p.DeveloperName, profMap);
        String groupId = newGroupId();
        List<Metadata.Metadata> records = new List<Metadata.Metadata>{
            recordFor(WA_RECORD, curSet, WhatsApp_Setting__mdt.SObjectType, activeChanges)
        };
        List<Intake_Config_Change__c> logs = new List<Intake_Config_Change__c>{
            change(groupId, 'WhatsApp: Facebook / Meta account',
                'Switched active Meta profile', WA_RECORD + '.Active_Profile__c',
                display(curSet?.Account_Label__c), String.valueOf(profMap.get('Account_Name__c')))
        };
        deployDeferred(records, logs);
        return groupId;
    }

    private static Map<String, Object> buildActivationMap(String devName, Map<String, Object> prof) {
        return new Map<String, Object>{
            'Active_Profile__c' => devName,
            'Account_Label__c' => prof.get('Account_Name__c'),
            'Display_Phone_Number__c' => prof.get('Display_Phone_Number__c'),
            'Meta_App_Id__c' => prof.get('Meta_App_Id__c'),
            'WABA_Id__c' => prof.get('WABA_Id__c'),
            'Phone_Number_Id__c' => prof.get('Phone_Number_Id__c'),
            'Access_Token__c' => null,
            'App_Secret__c' => null,
            'Verify_Token__c' => null,
            'Graph_API_Version__c' => prof.get('Graph_API_Version__c')
        };
    }

    @TestVisible
    private static String normalizeProfileDevName(String raw) {
        String clean = (raw == null ? '' : raw).replaceAll('[^A-Za-z0-9]+', '_').replaceAll('^_+|_+$', '');
        if (String.isBlank(clean)) clean = 'Meta_Profile';
        if (!Pattern.matches('^[A-Za-z].*', clean)) clean = 'P_' + clean;
        return clean.left(40);
    }

    private static String cleanOrNull(Object raw, Integer maxLen) {
        String v = raw == null ? '' : String.valueOf(raw).trim();
        return String.isBlank(v) ? null : v.left(maxLen);
    }

    @AuraEnabled
    public static Map<String, Object> sendTestWhatsApp(String toPhone) {
        requireEdit();
        String clean = String.isBlank(toPhone) ? null : toPhone.trim();
        if (String.isBlank(clean)) throw error('Enter a recipient WhatsApp phone number (e.g. 919876543210).');
        String msg = 'Test message from Salesforce WhatsApp Configuration (' + UserInfo.getName() + ').';
        return WhatsAppUtils.sendTextMessageSync(msg, clean);
    }

    @AuraEnabled
    public static Integer retryJob(String action) {
        requireEdit();
        if (action == 'runNow') {
            Integer restarted = IntakeRouter.runRetry();
            Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Retries', 'Run retry now',
                'Job.RunNow', '-', 'Restarted ' + restarted + ' record(s)');
            log.Status__c = 'Applied';
            insert log;
            return restarted;
        }
        List<CronTrigger> jobs = [SELECT Id, CronExpression FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME LIMIT 1];
        String before = jobs.isEmpty() ? 'Not scheduled' : 'Scheduled (' + jobs[0].CronExpression + ')';
        String cron = IntakeRouter.hourlyCron(IntakeRouter.getSettings().retryRunMinute);
        if (action == 'stop') {
            if (jobs.isEmpty()) throw error('The job is not scheduled.');
            System.abortJob(jobs[0].Id);
        } else if (action == 'start' || action == 'reschedule') {
            if (action == 'start' && !jobs.isEmpty()) throw error('The job is already scheduled.');
            if (!jobs.isEmpty()) System.abortJob(jobs[0].Id);
            System.schedule(IntakeRouter.JOB_NAME, cron, new IntakeRouter.RetryJob());
        } else {
            throw error('Unknown action.');
        }
        Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Retries', 'Hourly retry job', 'Job.' + IntakeRouter.JOB_NAME,
            before, action == 'stop' ? 'Not scheduled' : 'Scheduled (' + cron + ')');
        log.Status__c = 'Applied';
        insert log;
        return 0;
    }

    // =====================================================================
    // Dynamic Reply Templates (Phase 1 — zero hardcoded prompts)
    // =====================================================================

    @AuraEnabled
    public static Map<String, Object> getReplyTemplates() {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (WhatsApp_Reply_Template__c t : [
            SELECT Id, Name, Event_Key__c, Body_Text__c, Buttons_JSON__c, Description__c,
                   Is_Active__c, Is_System_Default__c, LastModifiedDate, LastModifiedBy.Name
            FROM WhatsApp_Reply_Template__c
            ORDER BY Is_Active__c DESC, Event_Key__c ASC, Name ASC
        ]) {
            rows.add(new Map<String, Object>{
                'id' => t.Id,
                'name' => t.Name,
                'eventKey' => t.Event_Key__c,
                'bodyText' => t.Body_Text__c,
                'buttonsJson' => t.Buttons_JSON__c,
                'description' => t.Description__c,
                'isActive' => t.Is_Active__c,
                'isSystemDefault' => t.Is_System_Default__c,
                'lastModifiedDate' => t.LastModifiedDate,
                'lastModifiedBy' => t.LastModifiedBy != null ? t.LastModifiedBy.Name : ''
            });
        }
        return new Map<String, Object>{
            'templates' => rows,
            'catalog' => buildTemplateEventCatalog()
        };
    }

    @AuraEnabled
    public static Map<String, Object> seedDefaultReplyTemplates() {
        requireEdit();
        Set<String> alreadySeeded = new Set<String>();
        for (WhatsApp_Reply_Template__c existing : [
            SELECT Event_Key__c FROM WhatsApp_Reply_Template__c WHERE Is_System_Default__c = true
        ]) {
            if (String.isNotBlank(existing.Event_Key__c)) alreadySeeded.add(existing.Event_Key__c);
        }

        List<WhatsApp_Reply_Template__c> toInsert = new List<WhatsApp_Reply_Template__c>();
        for (TemplateEventInfo info : buildTemplateEventCatalog()) {
            if (alreadySeeded.contains(info.eventKey)) continue;
            toInsert.add(new WhatsApp_Reply_Template__c(
                Name = ('Standard — ' + info.label).left(80),
                Event_Key__c = info.eventKey,
                Body_Text__c = info.defaultBody,
                Buttons_JSON__c = info.defaultButtonsJson,
                Description__c = info.description == null ? null : info.description.left(255),
                Is_Active__c = false,
                Is_System_Default__c = true
            ));
        }
        if (!toInsert.isEmpty()) {
            insert toInsert;
            Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Reply templates',
                'Imported built-in starter templates', 'ReplyTemplate.Seed', '0', String.valueOf(toInsert.size()) + ' templates');
            log.Status__c = 'Applied';
            insert log;
        }
        WhatsAppWebhook.clearTemplateCache();
        return getReplyTemplates();
    }

    @AuraEnabled
    public static Map<String, Object> saveReplyTemplate(String templateJson) {
        requireEdit();
        if (String.isBlank(templateJson)) throw error('Template payload cannot be empty.');
        Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(templateJson);
        String recIdStr = raw.get('id') == null ? null : String.valueOf(raw.get('id')).trim();
        Id recId = String.isBlank(recIdStr) ? null : (Id) recIdStr;
        String name = raw.get('name') == null ? null : String.valueOf(raw.get('name')).trim();
        String eventKey = raw.get('eventKey') == null ? null : String.valueOf(raw.get('eventKey')).trim();
        String bodyText = raw.get('bodyText') == null ? null : String.valueOf(raw.get('bodyText')).trim();
        String buttonsJson = raw.get('buttonsJson') == null ? null : String.valueOf(raw.get('buttonsJson')).trim();
        String description = raw.get('description') == null ? null : String.valueOf(raw.get('description')).trim();
        Boolean isActive = raw.get('isActive') == true;

        if (String.isBlank(name)) throw error('Template Name is required.');
        if (String.isBlank(eventKey)) throw error('Flow Step / Event Key is required.');
        if (String.isBlank(bodyText)) throw error('Message Body cannot be blank.');

        String normalizedButtons = normalizeButtonsJson(buttonsJson);

        WhatsApp_Reply_Template__c target = recId != null
            ? new WhatsApp_Reply_Template__c(Id = recId)
            : new WhatsApp_Reply_Template__c(Is_System_Default__c = false);
        target.Name = name.left(80);
        target.Event_Key__c = eventKey.left(80);
        target.Body_Text__c = bodyText.left(32000);
        target.Buttons_JSON__c = normalizedButtons;
        target.Description__c = String.isBlank(description) ? null : description.left(255);
        target.Is_Active__c = isActive;

        if (isActive) {
            deactivateSiblingTemplates(target.Event_Key__c, recId);
        }
        upsert target;

        Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Reply templates',
            target.Name + ' (' + target.Event_Key__c + ')',
            'ReplyTemplate.' + target.Event_Key__c,
            recId == null ? '(new)' : 'Updated',
            (isActive ? '[Active] ' : '[Inactive] ') + target.Body_Text__c.left(200));
        log.Status__c = 'Applied';
        insert log;

        WhatsAppWebhook.clearTemplateCache();
        return getReplyTemplates();
    }

    @AuraEnabled
    public static Map<String, Object> toggleReplyTemplateActive(Id templateId, Boolean active) {
        requireEdit();
        if (templateId == null) throw error('Template Id is required.');
        WhatsApp_Reply_Template__c tpl = [
            SELECT Id, Name, Event_Key__c, Is_Active__c
            FROM WhatsApp_Reply_Template__c
            WHERE Id = :templateId
            LIMIT 1
        ];
        Boolean makeActive = (active == true);
        if (makeActive) {
            deactivateSiblingTemplates(tpl.Event_Key__c, tpl.Id);
        }
        String beforeState = tpl.Is_Active__c ? 'Active' : 'Inactive';
        tpl.Is_Active__c = makeActive;
        update tpl;

        Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Reply templates',
            tpl.Name + ' (' + tpl.Event_Key__c + ')',
            'ReplyTemplate.' + tpl.Event_Key__c,
            beforeState, makeActive ? 'Active' : 'Inactive');
        log.Status__c = 'Applied';
        insert log;

        WhatsAppWebhook.clearTemplateCache();
        return getReplyTemplates();
    }

    @AuraEnabled
    public static Map<String, Object> deleteReplyTemplate(Id templateId) {
        requireEdit();
        if (templateId == null) throw error('Template Id is required.');
        WhatsApp_Reply_Template__c tpl = [
            SELECT Id, Name, Event_Key__c
            FROM WhatsApp_Reply_Template__c
            WHERE Id = :templateId
            LIMIT 1
        ];
        delete tpl;

        Intake_Config_Change__c log = change(newGroupId(), 'WhatsApp: Reply templates',
            tpl.Name + ' (' + tpl.Event_Key__c + ')',
            'ReplyTemplate.' + tpl.Event_Key__c,
            tpl.Name, '(deleted)');
        log.Status__c = 'Applied';
        insert log;

        WhatsAppWebhook.clearTemplateCache();
        return getReplyTemplates();
    }

    private static void deactivateSiblingTemplates(String eventKey, Id excludeId) {
        List<WhatsApp_Reply_Template__c> siblings = [
            SELECT Id, Is_Active__c
            FROM WhatsApp_Reply_Template__c
            WHERE Event_Key__c = :eventKey AND Is_Active__c = true AND Id != :excludeId
        ];
        if (!siblings.isEmpty()) {
            for (WhatsApp_Reply_Template__c s : siblings) s.Is_Active__c = false;
            update siblings;
        }
    }

    private static String normalizeButtonsJson(String rawJson) {
        if (String.isBlank(rawJson)) return null;
        try {
            Object parsedObj = JSON.deserializeUntyped(rawJson);
            if (!(parsedObj instanceof List<Object>)) throw error('Buttons JSON must be a JSON array.');
            List<Map<String, String>> out = new List<Map<String, String>>();
            for (Object item : (List<Object>) parsedObj) {
                if (!(item instanceof Map<String, Object>)) continue;
                Map<String, Object> m = (Map<String, Object>) item;
                String idVal = m.get('id') == null ? null : String.valueOf(m.get('id')).trim();
                String titleVal = m.get('title') == null ? null : String.valueOf(m.get('title')).trim();
                if (String.isBlank(idVal) || String.isBlank(titleVal)) {
                    throw error('Each interactive button needs both an id and a title.');
                }
                if (titleVal.length() > 20) {
                    throw error('WhatsApp button labels cannot exceed 20 characters ("' + titleVal + '").');
                }
                out.add(new Map<String, String>{ 'id' => idVal.left(256), 'title' => titleVal });
            }
            if (out.size() > 3) throw error('WhatsApp supports up to 3 interactive reply buttons per message.');
            return out.isEmpty() ? null : JSON.serialize(out);
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception e) {
            throw error('Invalid interactive buttons format: ' + e.getMessage());
        }
    }

    private static List<TemplateEventInfo> buildTemplateEventCatalog() {
        List<TemplateEventInfo> items = new List<TemplateEventInfo>();
        items.add(evInfo(WhatsAppWebhook.TPL_WELCOME_TITLE, 'Welcome card heading', 'Welcome',
            'Bold heading shown at the top of the interactive Welcome menu card.',
            WhatsAppWebhook.DEFAULT_WELCOME_TITLE, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_WELCOME_BODY, 'Welcome menu prompt & buttons', 'Welcome',
            'Greeting body and up to 3 interactive choice buttons sent when someone says Hi.',
            WhatsAppWebhook.DEFAULT_WELCOME_BODY,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_RESUME, 'title' => 'Resume' },
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_JD, 'title' => 'Job Description' },
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_TEXT, 'title' => 'Content Text' }
            }),
            new List<String>{ '{senderName}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_RECEIPT_DOC, 'Immediate receipt (Document)', 'Receipts',
            'Sent immediately when a PDF or DOCX resume/JD arrives.',
            WhatsAppWebhook.DEFAULT_RECEIPT_DOC, null, new List<String>{ '{fileName}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_RECEIPT_MSG, 'Immediate receipt (Long text)', 'Receipts',
            'Sent immediately when a pasted long text resume or JD arrives.',
            WhatsAppWebhook.DEFAULT_RECEIPT_MSG, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_MISSING_CONTACT, 'Ask for missing contact details', 'Follow-ups',
            'Sent when a resume has a name but no Email, Phone, or LinkedIn.',
            WhatsAppWebhook.DEFAULT_MISSING_CONTACT,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_CANCEL, 'title' => 'Cancel' }
            }),
            new List<String>{ '{candidateName}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_MISSING_FIELDS, 'Ask for remaining missing field (e.g. LinkedIn)', 'Follow-ups',
            'Sent right after creating a Candidate when 1 or 2 contact fields are still blank.',
            WhatsAppWebhook.DEFAULT_MISSING_FIELDS,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_DONE, 'title' => 'Done' }
            }),
            new List<String>{ '{candidateName}', '{link}', '{missingFields}', '{askLine}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_CANDIDATE_UPDATED, 'Candidate details updated confirmation', 'Updates & Closing',
            'Confirmed single message sent after adding or correcting Email, Phone, or LinkedIn.',
            WhatsAppWebhook.DEFAULT_CANDIDATE_UPDATED, null,
            new List<String>{ '{candidateName}', '{link}', '{updatedFields}', '{actionSummary}', '{completionNote}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_CLOSING_REPLY, 'Closing reply (Done / skip / bye)', 'Updates & Closing',
            'Warm closing message sent when the sender taps Done or types bye/skip.',
            WhatsAppWebhook.DEFAULT_CLOSING_REPLY, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_MISSING_COMPANY, 'Ask for missing Client / Company', 'Follow-ups',
            'Sent when a Job Description has no Client / Company name.',
            WhatsAppWebhook.DEFAULT_MISSING_COMPANY,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_CANCEL, 'title' => 'Cancel' }
            }),
            new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_JD_DECISION, 'Duplicate Job Description choice', 'Follow-ups',
            'Asked when a matching Job Description Opportunity already exists.',
            WhatsAppWebhook.DEFAULT_JD_DECISION,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_JD_EXISTING, 'title' => 'Use Existing' },
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_JD_NEW, 'title' => 'Create New' },
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_CANCEL, 'title' => 'Cancel' }
            }),
            new List<String>{ '{opportunityName}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_FINAL_INTRO, 'Final summary opening line', 'Summary & Security',
            'Opening line of final outcome messages (Completed / Duplicate / Rejected).',
            WhatsAppWebhook.DEFAULT_FINAL_INTRO, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_FINAL_FOOTER, 'Final summary closing line', 'Summary & Security',
            'Closing footer at the bottom of final outcome messages.',
            WhatsAppWebhook.DEFAULT_FINAL_FOOTER, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_UNAUTHORIZED, 'Unregistered sender reply', 'Summary & Security',
            'Sent when internal-user restriction is enabled and an unregistered number messages.',
            WhatsAppWebhook.DEFAULT_UNAUTHORIZED, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_TYPE_MISMATCH_RESUME, 'Mismatch: Sent JD when Resume chosen', 'Validation & Delete',
            'Sent when Resume is selected in the menu but a Job Description is submitted.',
            WhatsAppWebhook.DEFAULT_TYPE_MISMATCH_RESUME,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_MENU, 'title' => 'Change Option' }
            }),
            new List<String>{ '{requestedType}', '{detectedType}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_TYPE_MISMATCH_JD, 'Mismatch: Sent Resume when JD chosen', 'Validation & Delete',
            'Sent when Job Description is selected in the menu but a Resume is submitted.',
            WhatsAppWebhook.DEFAULT_TYPE_MISMATCH_JD,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_MENU, 'title' => 'Change Option' }
            }),
            new List<String>{ '{requestedType}', '{detectedType}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_CONTENT_TEXT_NO_FILES, 'Content Text: File attachment blocked', 'Validation & Delete',
            'Sent when Content Text is selected and a PDF/DOCX/image file is sent instead of pasted text.',
            WhatsAppWebhook.DEFAULT_CONTENT_TEXT_NO_FILES,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_MENU, 'title' => 'Change Option' }
            }),
            new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_DELETE_CONFIRM, 'Delete record confirmation prompt', 'Validation & Delete',
            '2-step confirmation asked before deleting a Candidate or Job Description from WhatsApp.',
            WhatsAppWebhook.DEFAULT_DELETE_CONFIRM,
            JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_CONFIRM_DELETE, 'title' => 'Confirm Delete' },
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_CANCEL, 'title' => 'Cancel' }
            }),
            new List<String>{ '{recordLabel}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_DELETE_CONFIRMED, 'Record deleted confirmation', 'Validation & Delete',
            'Sent after a Candidate or Job Description record has been deleted from Salesforce.',
            WhatsAppWebhook.DEFAULT_DELETE_CONFIRMED, null, new List<String>{ '{recordLabel}' }));
        items.add(evInfo(WhatsAppWebhook.TPL_DELETE_NOT_FOUND, 'Delete record not found', 'Validation & Delete',
            'Sent when no matching Candidate or Job Description created from this number is found.',
            WhatsAppWebhook.DEFAULT_DELETE_NOT_FOUND, null, new List<String>()));
        items.add(evInfo(WhatsAppWebhook.TPL_INVALID_LINKEDIN, 'Invalid LinkedIn URL validation', 'Validation & Delete',
            'Sent when an invalid, non-personal (/company/), or external URL is submitted instead of a personal /in/ LinkedIn link.',
            WhatsAppWebhook.DEFAULT_INVALID_LINKEDIN, null, new List<String>()));
        return items;
    }

    private static TemplateEventInfo evInfo(
        String eventKey,
        String label,
        String category,
        String description,
        String defaultBody,
        String defaultButtonsJson,
        List<String> tokens
    ) {
        TemplateEventInfo t = new TemplateEventInfo();
        t.eventKey = eventKey;
        t.label = label;
        t.category = category;
        t.description = description;
        t.defaultBody = defaultBody;
        t.defaultButtonsJson = defaultButtonsJson;
        t.tokens = tokens;
        return t;
    }

    @AuraEnabled
    public static String restoreChange(Id changeId) {
        requireEdit();
        blockWhileApplying();
        Intake_Config_Change__c h = [
            SELECT Setting_Key__c, Old_Value__c, Section__c FROM Intake_Config_Change__c WHERE Id = :changeId LIMIT 1
        ];
        if (String.isBlank(h.Setting_Key__c) || !h.Setting_Key__c.contains('__c')) {
            throw error('This change cannot be restored automatically.');
        }
        List<String> parts = h.Setting_Key__c.split('\\.');
        String fullName = parts[0] + '.' + parts[1];
        String api = parts[2];
        if (api == 'Access_Token__c' || api == 'App_Secret__c') {
            throw error('Masked secrets cannot be restored from history. Re-enter the secret directly under Facebook / Meta account.');
        }
        String record = fullName == SETTING_RECORD ? 'setting' : (fullName == WA_RECORD ? 'whatsapp' : null);
        if (record == null) throw error('This change cannot be restored from WhatsApp Configuration.');

        String oldValue = h.Old_Value__c == null ? '' : h.Old_Value__c;
        Object v = oldValue == '(blank)' ? null : (oldValue == 'On' ? (Object) true : (oldValue == 'Off' ? (Object) false : oldValue));
        return saveFields(record, new Map<String, Object>{ api => v }, null, h.Section__c);
    }

    // =====================================================================
    // Helpers
    // =====================================================================

    private static WhatsApp_Setting__mdt queryWhatsAppSetting() {
        if (Test.isRunningTest()) {
            return WhatsAppUtils.getSetting();
        }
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
        return rows.isEmpty() ? null : rows[0];
    }

    public static Boolean canEdit() {
        if (permissionOverride != null) return permissionOverride;
        return FeatureManagement.checkPermission(PERMISSION_WA) || FeatureManagement.checkPermission(PERMISSION_INTAKE);
    }

    private static void requireEdit() {
        if (!canEdit()) throw error('You can view these settings but not change them. Ask an administrator for the "Manage WhatsApp Configuration" permission.');
    }

    private static void blockWhileApplying() {
        Datetime since = Datetime.now().addMinutes(-15);
        if ([SELECT COUNT() FROM Intake_Config_Change__c WHERE Status__c = 'Applying' AND CreatedDate > :since] > 0) {
            throw error('A previous change is still being applied. Please wait a moment and refresh.');
        }
    }

    private static Metadata.CustomMetadata recordFor(String fullName, SObject current, Schema.SObjectType type, Map<String, Object> changes) {
        Metadata.CustomMetadata md = new Metadata.CustomMetadata();
        md.fullName = fullName;
        md.label = current == null ? fullName.substringAfter('.') : String.valueOf(current.get('MasterLabel'));
        Boolean stripSecrets = type == WhatsApp_Setting__mdt.SObjectType || type == WhatsApp_Meta_Profile__mdt.SObjectType;
        for (Schema.SObjectField sf : type.getDescribe().fields.getMap().values()) {
            String api = sf.getDescribe().getName();
            if (!api.endsWith('__c')) continue;
            Metadata.CustomMetadataValue v = new Metadata.CustomMetadataValue();
            v.field = api;
            v.value = (stripSecrets && SECRET_CRED_FIELDS.contains(api))
                ? null
                : (changes.containsKey(api) ? changes.get(api) : (current == null ? null : current.get(api)));
            md.values.add(v);
        }
        return md;
    }

    private static void deploy(List<Metadata.Metadata> records, List<Intake_Config_Change__c> log) {
        if (records.isEmpty()) {
            for (Intake_Config_Change__c c : log) c.Status__c = 'Applied';
            insert log;
            return;
        }
        String groupId = log.isEmpty() ? newGroupId() : log[0].Change_Group__c;
        for (Intake_Config_Change__c c : log) c.Status__c = 'Applying';
        Metadata.DeployContainer container = new Metadata.DeployContainer();
        for (Metadata.Metadata r : records) container.addMetadata(r);
        if (Test.isRunningTest()) {
            insert log;
            return;
        }
        Id jobId = Metadata.Operations.enqueueDeployment(container, new IntakeConfigDeployCallback(groupId, log));
        lastDeployId = jobId;
        for (Intake_Config_Change__c c : log) c.Deploy_Job_Id__c = jobId;
        System.enqueueJob(new IntakeConfigDeployCallback.LogWriter(groupId, log));
    }

    /** Runs Metadata.Operations.enqueueDeployment in a separate transaction after non-setup DML (e.g. WhatsApp_Credential__c). */
    private static void deployDeferred(List<Metadata.Metadata> records, List<Intake_Config_Change__c> log) {
        if (Test.isRunningTest()) {
            deploy(records, log);
            return;
        }
        System.enqueueJob(new MetadataDeployQueueable(records, log));
    }

    public class MetadataDeployQueueable implements Queueable {
        private List<Metadata.Metadata> records;
        private List<Intake_Config_Change__c> log;
        public MetadataDeployQueueable(List<Metadata.Metadata> records, List<Intake_Config_Change__c> log) {
            this.records = records;
            this.log = log;
        }
        public void execute(QueueableContext ctx) {
            deploy(records, log);
        }
    }

    private static Intake_Config_Change__c change(String groupId, String section, String setting, String key, String oldValue, String newValue) {
        return new Intake_Config_Change__c(
            Change_Group__c = groupId,
            Section__c = section == null ? null : section.left(80),
            Setting__c = setting == null ? null : setting.left(255),
            Setting_Key__c = key.left(255),
            Old_Value__c = oldValue == null ? null : oldValue.left(5000),
            New_Value__c = newValue == null ? null : newValue.left(5000)
        );
    }

    @TestVisible
    private static String maskSecret(String val) {
        if (String.isBlank(val)) return '(blank)';
        String t = val.trim();
        return t.length() <= 4 ? '****' : '****' + t.right(4);
    }

    private static String display(Object v) {
        if (v == null || String.valueOf(v) == '') return '(blank)';
        if (v instanceof Boolean) return ((Boolean) v) ? 'On' : 'Off';
        if (v instanceof Decimal) return String.valueOf(((Decimal) v).setScale(0));
        return String.valueOf(v);
    }

    @TestVisible
    private static Boolean sameValue(Object a, Object b) {
        String x = a == null ? '' : String.valueOf(a).trim();
        String y = b == null ? '' : String.valueOf(b).trim();
        if (a instanceof Boolean || b instanceof Boolean) return (a == true || x == 'true') == (b == true || y == 'true');
        try { if (x != '' && y != '') return Decimal.valueOf(x) == Decimal.valueOf(y); } catch (Exception ignored) {}
        return x == y;
    }

    private static List<String> splitList(String raw) {
        List<String> out = new List<String>();
        if (String.isBlank(raw)) return out;
        for (String p : raw.split('[,;\\s]+')) if (String.isNotBlank(p)) out.add(p.trim());
        return out;
    }

    private static String newGroupId() {
        return EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(16);
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}