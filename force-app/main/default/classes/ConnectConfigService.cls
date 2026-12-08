/**
 * Reads iBRAVE Connect feature switch and runtime limits from Connect_Setting__mdt.Default.
 * Keeps all defaults fail-safe when custom metadata is unavailable.
 */
public with sharing class ConnectConfigService {

    public class Settings {
        @AuraEnabled public Boolean enabled = true;
        @AuraEnabled public String portalBaseUrl;
        @AuraEnabled public Integer tokenExpiryHours = 168;
        @AuraEnabled public Integer maxRepliesPerHour = 10;
        @AuraEnabled public Integer maxAttachmentMb = 5;
    }

    @TestVisible private static Settings testOverride;

    public static Settings getSettings() {
        if (Test.isRunningTest() && testOverride != null) {
            return testOverride;
        }
        Settings s = new Settings();
        Connect_Setting__mdt row = Connect_Setting__mdt.getInstance('Default');
        if (row != null) {
            s.enabled = (row.Connect_Enabled__c == true);
            s.portalBaseUrl = String.isNotBlank(row.Portal_Base_Url__c)
                ? row.Portal_Base_Url__c.trim().removeEnd('/')
                : null;
            if (row.Token_Expiry_Hours__c != null && row.Token_Expiry_Hours__c > 0) {
                s.tokenExpiryHours = Integer.valueOf(row.Token_Expiry_Hours__c);
            }
            if (row.Max_Replies_Per_Hour__c != null && row.Max_Replies_Per_Hour__c > 0) {
                s.maxRepliesPerHour = Integer.valueOf(row.Max_Replies_Per_Hour__c);
            }
            if (row.Max_Attachment_MB__c != null && row.Max_Attachment_MB__c > 0) {
                s.maxAttachmentMb = Integer.valueOf(row.Max_Attachment_MB__c);
            }
        }
        return s;
    }

    public static Boolean isEnabled() {
        return getSettings().enabled == true;
    }

    public static void ensureEnabled() {
        if (!isEnabled()) {
            AuraHandledException ex = new AuraHandledException('iBRAVE Connect is currently disabled by your administrator.');
            ex.setMessage('iBRAVE Connect is currently disabled by your administrator.');
            throw ex;
        }
    }
}