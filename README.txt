EXAMGUARD 2.0 — EXISTING PROJECT UPDATE

IMPORTANT: This update is designed for the SAME Supabase project already used by ExamGuard. Do not create a new Supabase project and do not run the old schema again. Keep a backup of the current website files before replacing them.

WHAT IS INCLUDED
- Existing teacher-code/password workspaces and student name + registration number entry.
- Objective and theory question types; a test can be objective-only, theory-only or mixed.
- Theory responses can be typed. When the teacher enables attachments, students may attach an image or PDF of workings (maximum 3 MB per file).
- Teacher can review theory submissions and enter a mark and feedback. The current marking screen uses simple browser prompts; a richer marking interface is a planned usability improvement.
- Smart Bulk Question Importer: copy a strict ChatGPT prompt, paste questions, or extract text from CSV/XLSX/DOCX/PDF. It creates editable preview cards before questions are added to the test.
- Question parser recognises Question:, A.–D. and Correct Answer: labels. It is a local rule-based parser, not an AI model; messy layouts may need manual correction. The AI step is the teacher's chosen AI assistant generating the formatted questions.
- Teacher can remove a test code. This permanently deletes that test and its submissions so the code can be reused. A confirmation is required.
- Configurable concurrent active-attempt capacity (default 300).
- Optional student watermark, shuffled question order and shuffled objective options.
- CSV results export.
- Support this project button with the OPay details requested by the project owner.

UPDATE THE EXISTING SUPABASE PROJECT
1. Open the existing ExamGuard Supabase project (the one whose URL is already in config.js).
2. Open SQL Editor and create a new query.
3. Paste the entire contents of schema-v2-migration.sql and run it ONCE. This migration is additive: it alters the existing eg_* tables and adds eg_attempts. It does not drop existing teacher accounts or tests.
4. If SQL reports any error, stop and resolve it before replacing the live site. Do not run the migration repeatedly unless the first run completed successfully; most statements are repeat-safe, but inspect errors first.

PUBLISH THE WEBSITE
1. Download/keep a backup of your current website repository.
2. Replace the old site files with index.html, style.css, app.js and config.js from this folder.
3. Keep schema-v2-migration.sql and this README somewhere safe; they are setup files, not required by the browser.
4. Publish the website using your existing GitHub Pages workflow.
5. Test with a teacher workspace and a separate student browser/device before giving the link to a class.

IMPORTANT LIMITATIONS — READ BEFORE A REAL EXAM
- The student registration number is self-entered. Duplicate submissions for the same test + registration number are blocked, and the database enforces the concurrent active-attempt limit. This cannot stop someone inventing a different registration number or creating an alternate identity. To prevent that, the university must verify students against an approved roster or issue individual access tokens.
- Browser focus detection is only a deterrent. It cannot prevent external cameras, screenshots, phones, AI tools or another device.
- The importer is a format parser, not a built-in LLM. It does not send a teacher's files to an AI provider. Review every imported question and correct answer.
- File extraction depends on CDN libraries and internet access. Scanned/image-only PDFs may not contain extractable text and need OCR or manual typing. DOCX/PDF/Excel layouts vary.
- Theory attachments are stored in the Supabase database as encoded data, not in Supabase Storage. Keep the 3 MB limit and avoid large classes uploading many high-resolution files; database storage and backup usage can grow quickly. Do not upload sensitive personal documents.
- The answer-release setting is stored with each assessment, but student-side detailed answer review is not yet implemented. Theory marking is available to the teacher; the result view is currently basic.
- The “one question at a time” and “lock previous question” controls are not included in this build. Do not promise these features yet.
- The support account details are public on the site. Anyone can see them. Verify the recipient name before transferring.
- This is a classroom pilot, not a certified high-stakes exam system. For institutional use, add roster verification, administrator-controlled teacher invitations, stronger audit logs, robust autosave/network recovery, accessibility/accommodation settings and security review.

CONFIGURATION
config.js contains the existing Supabase URL and publishable key. A publishable key is intended for browser use. Never put a Supabase secret/service_role key in any website file or GitHub repository.
