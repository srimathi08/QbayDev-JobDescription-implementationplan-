/**
 * Shared file helpers for the intake channels (P12 Shared Apex Services, 07-12-2026).
 *
 * One home for the file jobs that were spread over several classes. Each method is a copy of the logic that the
 * named class uses today, so moving a caller here changes nothing it does:
 *   docxText               - DocxText.extract (Word text)
 *   isLockedPdf            - IntakeFileCheck.isLockedPdf (password-protected PDF, Base64 search)
 *   isPasswordProtectedPdf - IntakeRouter.isPasswordProtectedPdf (the WhatsApp check, hex search)
 *   textToPdf              - parseEmail.bodyAsPdf (text -> PDF)
 *   fileType               - parseEmail.extensionOf (file type from name or MIME type)
 *   text copy helpers      - the "(text copy)" PDF made for the AI from a Word file (IntakeRouter / IntakeProcessor)
 * The old methods stay where they are for the classes that have not moved yet.
 * The two locked-PDF checks detect differently and are kept separate on purpose.
 */
public without sharing class FileTextService {

    /** Title ending of the AI's text copy of a Word file; must equal IntakeProcessor.TEXT_COPY_SUFFIX. */
    public static final String TEXT_COPY_SUFFIX = ' (text copy)';

    /** Locked-PDF check: files above this size are not inspected (same as IntakeFileCheck.MAX_CHECK_BYTES). */
    public static final Integer MAX_LOCK_CHECK_BYTES = 4 * 1024 * 1024;

    // =====================================================================
    // Word text (copy of DocxText)
    // =====================================================================

    /** Text of word/document.xml: one line per paragraph, table cells separated by " | ". Null when not a readable .docx. */
    public static String docxText(Blob docx) {
        if (docx == null || docx.size() == 0) return null;
        try {
            Compression.ZipReader reader = new Compression.ZipReader(docx);
            Compression.ZipEntry entry = reader.getEntry('word/document.xml');
            if (entry == null) return null;
            return docxXmlToText(reader.extract(entry).toString());
        } catch (Exception e) {
            UtilityClass.createElog(e, 'FileTextService', 'docxText');
            return null;
        }
    }

    @TestVisible
    private static String docxXmlToText(String xml) {
        if (String.isBlank(xml)) return null;
        String t = xml
            .replaceAll('<w:tab/>', ' ')
            .replaceAll('<w:br[^>]*/>', '\n')
            .replaceAll('</w:tc>', ' | ')
            .replaceAll('</w:p>', '\n')
            .replaceAll('<[^>]+>', '');
        t = t.unescapeXml().replaceAll('[ \\t]+', ' ').replaceAll('\\s*\\|\\s*\\n', '\n').replaceAll('\\n\\s*\\n+', '\n\n').trim();
        return String.isBlank(t) ? null : t;
    }

    // =====================================================================
    // Locked PDF, email / upload check (copy of IntakeFileCheck)
    // =====================================================================

    private static final List<String> LOCK_PATTERNS = buildLockPatterns();
    private static Map<Id, Boolean> lockCache = new Map<Id, Boolean>();

    /** True when this file version is a PDF of at most MAX_LOCK_CHECK_BYTES with an encryption dictionary. Never throws. */
    public static Boolean isLockedPdf(ContentVersion file) {
        if (file == null || file.Id == null) return false;
        if (lockCache.containsKey(file.Id)) return lockCache.get(file.Id);
        Boolean result = false;
        try {
            Boolean pdf = file.FileExtension != null && file.FileExtension.equalsIgnoreCase('pdf');
            Boolean small = file.ContentSize != null && file.ContentSize > 0 && file.ContentSize <= MAX_LOCK_CHECK_BYTES;
            if (pdf && small) {
                List<ContentVersion> data = [SELECT VersionData FROM ContentVersion WHERE Id = :file.Id LIMIT 1];
                result = !data.isEmpty() && isLockedPdf(data[0].VersionData);
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'FileTextService', 'isLockedPdf');
            result = false;
        }
        lockCache.put(file.Id, result);
        return result;
    }

    /** True when the bytes contain "/Encrypt" (callers pass PDF files only). */
    public static Boolean isLockedPdf(Blob data) {
        if (data == null || data.size() < 20 || data.size() > MAX_LOCK_CHECK_BYTES) return false;
        String b64 = EncodingUtil.base64Encode(data);
        for (String p : LOCK_PATTERNS) {
            if (b64.contains(p)) return true;
        }
        return false;
    }

    /** Base64 fragments of "/Encrypt" for byte offsets 0, 1 and 2 (see IntakeFileCheck.buildPatterns). */
    @TestVisible
    private static List<String> buildLockPatterns() {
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

    // =====================================================================
    // Locked PDF, WhatsApp check (copy of IntakeRouter.isPasswordProtectedPdf)
    // =====================================================================

    /**
     * Detects standard PDF password encryption (/Encrypt + /Standard or /V /O /U dictionary keys)
     * within safe Apex heap headroom. Returns false on non-PDF or oversized blobs.
     */
    public static Boolean isPasswordProtectedPdf(Blob pdfBytes) {
        if (pdfBytes == null || pdfBytes.size() == 0) return false;
        if (((Long) pdfBytes.size() * 2) + Limits.getHeapSize() + 1500000L >= Limits.getLimitHeapSize()) {
            return false;
        }
        String hx = EncodingUtil.convertToHex(pdfBytes);
        Boolean hasEncrypt = hx.contains('2f456e6372797074') || hx.contains('2f656e6372797074');
        if (!hasEncrypt) return false;
        return hx.contains('5374616e64617264') || hx.contains('2f5620') || hx.contains('2f4f20') || hx.contains('2f5520');
    }

    /** Same check on a saved file version, when it is a PDF within safe heap limits. */
    public static Boolean isPasswordProtectedPdf(ContentVersion file) {
        if (file == null || file.Id == null || file.FileExtension == null || !file.FileExtension.equalsIgnoreCase('pdf')) {
            return false;
        }
        Integer sz = file.ContentSize == null ? 0 : file.ContentSize;
        if (((Long) sz * 3) + Limits.getHeapSize() + 1500000L >= Limits.getLimitHeapSize()) {
            return false;
        }
        List<ContentVersion> data = [SELECT VersionData FROM ContentVersion WHERE Id = :file.Id LIMIT 1];
        return !data.isEmpty() && isPasswordProtectedPdf(data[0].VersionData);
    }

    // =====================================================================
    // Text -> PDF and file type (copies of parseEmail.bodyAsPdf / extensionOf)
    // =====================================================================

    @TestVisible private static Boolean pdfInTests = false;

    /** PDF of a text (with an optional title line). Null when the PDF cannot be made, and in tests unless pdfInTests. */
    public static Blob textToPdf(String title, String text) {
        String html = '<html><body style="font-family:Arial,Helvetica,sans-serif;font-size:11pt;">'
            + (String.isBlank(title) ? '' : '<h3>' + title.escapeHtml4() + '</h3>')
            + '<div style="white-space:pre-wrap;">' + text.escapeHtml4().replace('\n', '<br/>') + '</div></body></html>';
        if (Test.isRunningTest() && !pdfInTests) return null;
        try {
            return Blob.toPdf(html);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'FileTextService', 'textToPdf');
            return null;
        }
    }

    /** File type: the name's extension (up to 5 letters), else from the MIME type; '' when unknown. */
    public static String fileType(String fileName, String mimeType) {
        if (String.isNotBlank(fileName) && fileName.contains('.')) {
            String e = fileName.substringAfterLast('.').toLowerCase().trim();
            if (e.length() > 0 && e.length() <= 5) return e;
        }
        String m = mimeType == null ? '' : mimeType.toLowerCase();
        if (m.contains('pdf')) return 'pdf';
        if (m.contains('wordprocessingml')) return 'docx';
        if (m.contains('msword')) return 'doc';
        if (m.startsWith('image/')) return m.substringAfter('image/').substringBefore(';');
        return '';
    }

    // =====================================================================
    // "(text copy)" of a Word file, for the AI
    // =====================================================================

    /** True for the AI's text copy of a Word file (by its title). */
    public static Boolean isTextCopy(ContentVersion f) {
        return f != null && f.Title != null && f.Title.endsWith(TEXT_COPY_SUFFIX);
    }

    /** True when the record already has a text copy (loop guard: never a second one). */
    public static Boolean hasTextCopy(Id recordId) {
        String copyPattern = '%' + TEXT_COPY_SUFFIX;
        return [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :recordId
                AND ContentDocument.Title LIKE :copyPattern] > 0;
    }

    /**
     * Reads the Word file's text and saves it as a PDF text copy on the record (a .txt copy when no PDF can be made).
     * Returns false, saving nothing, when the record already has a copy or the file has fewer than minChars characters
     * of text. Database errors are thrown to the caller.
     */
    public static Boolean createTextCopy(Id recordId, ContentVersion file, Integer minChars) {
        return createTextCopy(recordId, file, minChars, null, true);
    }

    /**
     * Same, with the two choices the callers make differently: pdfTitle is printed at the top of the PDF
     * (IntakeProcessor passes the file title, IntakeRouter none), and skipIfCopyExists is the loop guard
     * (IntakeRouter checks for an existing copy; IntakeProcessor already checks that the file is not a copy).
     */
    public static Boolean createTextCopy(Id recordId, ContentVersion file, Integer minChars, String pdfTitle, Boolean skipIfCopyExists) {
        if (skipIfCopyExists == true && hasTextCopy(recordId)) return false;
        List<ContentVersion> data = [SELECT VersionData FROM ContentVersion WHERE Id = :file.Id];
        String text = data.isEmpty() ? null : docxText(data[0].VersionData);
        data = null;
        if (String.isBlank(text) || text.length() < minChars) return false;
        String title = (file.Title == null ? 'Document' : file.Title).left(200) + TEXT_COPY_SUFFIX;
        Blob pdf = textToPdf(pdfTitle, text);
        insert new ContentVersion(
            Title = title,
            PathOnClient = title + (pdf != null ? '.pdf' : '.txt'),
            VersionData = pdf != null ? pdf : Blob.valueOf(text),
            FirstPublishLocationId = recordId
        );
        return true;
    }
}