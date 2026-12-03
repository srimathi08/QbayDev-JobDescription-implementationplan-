/**
 * Password-protected (locked) PDF detection for the intake pipeline (30-11-2026).
 *
 * Used ONLY on failure paths (IntakeRouter / IntakeProcessor), when a PDF would otherwise end as "not a resume or JD",
 * "the AI could not read the file" or "no data found". It never rejects a file on its own and is never run for files
 * that were read normally, so working files are not affected and cost nothing extra.
 *
 * How: an encrypted PDF has an /Encrypt entry in its trailer (or cross-reference stream). Apex cannot search bytes
 * directly, so the file is Base64-encoded and searched for the Base64 form of "/Encrypt" at each of the three
 * possible byte alignments (only characters that depend on "/Encrypt" itself are compared, slash included, so the
 * plain word "Encryption" in a resume does not match).
 *
 * Note: PDFs that only restrict printing/copying also carry /Encrypt but open without a password. That is why the
 * callers use this only when the AI extracted nothing from the file.
 */
public without sharing class IntakeFileCheck {

    /** Files above this size are not inspected (heap safety); they keep the normal result. */
    public static final Integer MAX_CHECK_BYTES = 4 * 1024 * 1024;

    /** Marker in the status message; parseEmail's acknowledgement rule looks for it. */
    public static final String LOCKED_MARKER = 'is password-protected, so';

    private static final List<String> PATTERNS = buildPatterns();
    private static Map<Id, Boolean> cache = new Map<Id, Boolean>();

    /** The status message for a locked file. */
    public static String lockedMessage(String fileName) {
        String name = String.isBlank(fileName) ? 'This file' : '"' + fileName + '"';
        return name + ' ' + LOCKED_MARKER + ' it cannot be read. Please send it again without a password '
            + '(for example open it and save it as a new PDF, or send the Word file). Nothing was created.';
    }

    /** True when this file version is a PDF of at most MAX_CHECK_BYTES with an encryption dictionary. Never throws. */
    public static Boolean isLockedPdf(ContentVersion file) {
        if (file == null || file.Id == null) return false;
        if (cache.containsKey(file.Id)) return cache.get(file.Id);
        Boolean result = false;
        try {
            Boolean pdf = file.FileExtension != null && file.FileExtension.equalsIgnoreCase('pdf');
            Boolean small = file.ContentSize != null && file.ContentSize > 0 && file.ContentSize <= MAX_CHECK_BYTES;
            if (pdf && small) {
                List<ContentVersion> data = [SELECT VersionData FROM ContentVersion WHERE Id = :file.Id LIMIT 1];
                result = !data.isEmpty() && isLockedPdf(data[0].VersionData);
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'IntakeFileCheck', 'isLockedPdf');
            result = false;
        }
        cache.put(file.Id, result);
        return result;
    }

    /** True when the bytes contain "/Encrypt" (callers pass PDF files only: checked by file extension). */
    public static Boolean isLockedPdf(Blob data) {
        if (data == null || data.size() < 20 || data.size() > MAX_CHECK_BYTES) return false;
        String b64 = EncodingUtil.base64Encode(data);
        for (String p : PATTERNS) {
            if (b64.contains(p)) return true;
        }
        return false;
    }

    /**
     * Base64 fragments of "/Encrypt" for byte offsets 0, 1 and 2 within a 3-byte group. For offset r the text is
     * prefixed with r filler bytes; only the characters that depend on "/Encrypt" alone are kept:
     *   r = 0: chars 0..7 ("/Encry"), r = 1: chars 2..11, r = 2: chars 3..11.
     */
    @TestVisible
    private static List<String> buildPatterns() {
        String target = '/Encrypt';
        List<String> out = new List<String>();
        for (Integer r = 0; r < 3; r++) {
            String filler = r == 0 ? '' : (r == 1 ? 'A' : 'AA');
            String enc = EncodingUtil.base64Encode(Blob.valueOf(filler + target));
            Integer startAt = r == 0 ? 0 : (r == 1 ? 2 : 3);
            Integer endAt = ((r + target.length()) / 3) * 4;
            out.add(enc.substring(startAt, endAt));
        }
        return out;
    }
}