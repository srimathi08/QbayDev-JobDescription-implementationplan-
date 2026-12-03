/**
 * Wording of the email acknowledgement and the failure alert (Intake Configuration tab, 30-11-2026).
 *
 * Every text has a key (Intake_Message__mdt DeveloperName) and a built-in fallback that the caller passes in,
 * which is exactly the text used before this class existed. A custom text is used only when
 *   - Intake Setting "Use Custom Wording" is on, and
 *   - the Intake Message record for that key has a non-blank Message Text.
 * Otherwise the fallback is returned unchanged, so switching the setting off restores the old emails at once.
 *
 * Placeholders are {0}, {1} ... Custom texts are filled by plain replacement (an apostrophe in a custom text is
 * kept as typed). Built-in label texts keep using String.format, exactly as before.
 */
public without sharing class IntakeText {

    @TestVisible private static Map<String, String> customTexts;

    /** Custom texts in effect (empty when custom wording is off). Never throws. */
    private static Map<String, String> active() {
        if (IntakeRouter.getSettings().useCustomWording != true) return new Map<String, String>();
        if (customTexts == null) {
            customTexts = new Map<String, String>();
            try {
                // SOQL, not getAll(): getAll() cuts long text fields at 255 characters
                for (Intake_Message__mdt m : [SELECT DeveloperName, Message_Text__c FROM Intake_Message__mdt]) {
                    if (String.isNotBlank(m.Message_Text__c)) customTexts.put(m.DeveloperName, m.Message_Text__c.trim());
                }
            } catch (Exception e) {
                UtilityClass.createElog(e, 'IntakeText', 'load');
            }
        }
        return customTexts;
    }

    /** The text for this key: the custom text when it applies, else the fallback. */
    public static String get(String key, String fallback) {
        String custom = active().get(key);
        return custom != null ? custom : fallback;
    }

    /** Like get(), with placeholders filled. The fallback is filled the same plain way. */
    public static String fill(String key, String fallback, List<Object> args) {
        return replace(get(key, fallback), args);
    }

    /**
     * For texts that come from custom labels: the label keeps its String.format behaviour (unchanged output);
     * a custom text is filled by plain replacement.
     */
    public static String formatLabel(String key, String labelText, List<Object> args) {
        String custom = active().get(key);
        return custom != null ? replace(custom, args) : String.format(labelText, args);
    }

    @TestVisible
    private static String replace(String text, List<Object> args) {
        if (text == null || args == null) return text;
        String out = text;
        for (Integer i = 0; i < args.size(); i++) {
            out = out.replace('{' + i + '}', args[i] == null ? '' : String.valueOf(args[i]));
        }
        return out;
    }
}