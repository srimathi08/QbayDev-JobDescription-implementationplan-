/**
 * CM-MSG-3 (15-12-2026): one place that turns a Salesforce error into a sentence a recruiter can act on.
 *
 *   throw aura(CmErrors.friendly('Could not save the job', e));
 *
 * Validation rule -> the rule's own message; required field -> "Please fill in Stage."; no access -> "You don't
 * have access ..."; record locked -> "Someone else is saving ..."; anything else -> logged to Error Log (through
 * Error_Log_Event__e, kept even when the caller rolls back) with a short reference the user can send to the admin.
 * An AuraHandledException is already written for users and is passed through unchanged.
 */
public with sharing class CmErrors {

    public static String friendly(String what, Exception e) {
        String lead = String.isBlank(what) ? 'That did not work' : what.trim().removeEnd('.').removeEnd(':');
        return lead + '. ' + reason(e);
    }

    /** The plain sentence alone (no "Could not ..." lead). */
    public static String reason(Exception e) {
        if (e == null) return logged(null);
        if (e instanceof AuraHandledException) return e.getMessage();
        if (e instanceof DmlException) {
            String s = fromDml((DmlException) e);
            if (s != null) return s;
        }
        String m = e.getMessage() == null ? '' : e.getMessage();
        if (e instanceof NoAccessException || e instanceof System.SecurityException
                || m.containsIgnoreCase('insufficient access') || m.containsIgnoreCase('Insufficient permissions')
                || m.containsIgnoreCase('INSUFFICIENT_ACCESS')) {
            return NO_ACCESS;
        }
        if (m.contains('UNABLE_TO_LOCK_ROW')) return LOCKED;
        return logged(e);
    }

    @TestVisible static final String NO_ACCESS = 'You don\'t have access to change this record or one of its fields. Ask your admin if you need it.';
    @TestVisible static final String LOCKED = 'Someone else is saving this record right now. Please try again in a moment.';

    static String fromDml(DmlException d) {
        if (d.getNumDml() == 0) return null;
        String type = String.valueOf(d.getDmlType(0));
        String msg = d.getDmlMessage(0);
        switch on type {
            when 'FIELD_CUSTOM_VALIDATION_EXCEPTION', 'FIELD_FILTER_VALIDATION_EXCEPTION', 'FIELD_INTEGRITY_EXCEPTION' {
                return sentence(msg);
            }
            when 'REQUIRED_FIELD_MISSING' {
                List<String> labels = labelsOf(d);
                return labels.isEmpty() ? sentence(msg) : 'Please fill in ' + String.join(labels, ', ') + '.';
            }
            when 'STRING_TOO_LONG' {
                List<String> labels = labelsOf(d);
                return labels.isEmpty() ? 'One of the values is too long. Please shorten it.'
                    : 'The text in ' + String.join(labels, ', ') + ' is too long. Please shorten it.';
            }
            when 'INVALID_EMAIL_ADDRESS' {
                return 'Please enter a valid email address.';
            }
            when 'DUPLICATE_VALUE', 'DUPLICATES_DETECTED' {
                return 'This would create a duplicate: ' + sentence(msg);
            }
            when 'INSUFFICIENT_ACCESS_OR_READONLY', 'INSUFFICIENT_ACCESS_ON_CROSS_REFERENCE_ENTITY', 'CANNOT_EXECUTE_FLOW_TRIGGER_INSUFFICIENT_ACCESS' {
                return NO_ACCESS;
            }
            when 'UNABLE_TO_LOCK_ROW' {
                return LOCKED;
            }
            when 'ENTITY_IS_DELETED' {
                return 'This record was deleted. Please refresh the page.';
            }
            when 'ENTITY_IS_LOCKED' {
                return 'This record is locked (for example, waiting for approval) and cannot be changed now.';
            }
        }
        return null;
    }

    static List<String> labelsOf(DmlException d) {
        List<String> out = new List<String>();
        List<Schema.SObjectField> fields = d.getDmlFields(0);
        if (fields != null) {
            for (Schema.SObjectField f : fields) out.add(f.getDescribe().getLabel());
        }
        if (out.isEmpty() && d.getDmlFieldNames(0) != null) out.addAll(d.getDmlFieldNames(0));
        return out;
    }

    static String sentence(String s) {
        s = s == null ? '' : s.trim();
        if (s == '') return 'Please check the values and try again.';
        return s.endsWith('.') || s.endsWith('!') || s.endsWith('?') ? s : s + '.';
    }

    /** Logs the original error with a short reference and returns the user sentence that carries it. */
    static String logged(Exception e) {
        String ref = 'CM-' + EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(6).toUpperCase();
        String loc = whereFrom(e);
        UtilityClass.createElog(e == null ? new CmException('Unknown error') : new CmException('[ref ' + ref + '] '
            + e.getTypeName() + ': ' + e.getMessage() + '\n' + e.getStackTraceString()),
            loc.substringBefore('.'), loc.substringAfter('.'));
        lastRef = ref;
        return 'Something went wrong. It has been logged (ref ' + ref + '). Please try again, or send this reference to your admin.';
    }
    @TestVisible static String lastRef;

    /** "Class.Method" of the first line of the stack trace, for the Error Log. */
    static String whereFrom(Exception e) {
        String st = e == null ? '' : e.getStackTraceString();
        String first = st.substringBefore('\n').substringBefore(':');
        first = first.removeStart('Class.');
        return String.isBlank(first) ? 'CmErrors.friendly' : first;
    }

    public class CmException extends Exception {}
}