import LightningDatatable from 'lightning/datatable';
import webUrlView from './webUrlView.html';
import webUrlEdit from './webUrlEdit.html';

/**
 * 22-12-2026 (CM-ACC-007): lightning-datatable with a "webUrl" column type. It shows a website as a link like the
 * standard url type, but edits it as plain text, so "www.zoho.com" can be typed the same way as on the New form
 * (the standard url editor refuses an address without http:// or https://). Callers add https:// on save
 * (withScheme).
 */
export default class CmDatatable extends LightningDatatable {
    static customTypes = {
        webUrl: {
            template: webUrlView,
            editTemplate: webUrlEdit,
            standardCellLayout: true
        }
    };
}

/** "www.zoho.com" -> "https://www.zoho.com"; blank and values with a scheme are kept. */
export function withScheme(value) {
    if (value === null || value === undefined) return value;
    const v = String(value).trim();
    if (!v || /^[a-z][a-z0-9+.-]*:/i.test(v)) return v;
    return 'https://' + v;
}
