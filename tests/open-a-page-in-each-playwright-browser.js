// Opens a page in Chromium, Firefox and WebKit with the Playwright that npm
// installed globally, and checks that each browser runs the page's script.
// Both test scripts in this directory run it: one in the dev container, the
// other on a system that local/local-setup.sh has set up.
//
// Usage: NODE_PATH="$(npm root --global)" node open-a-page-in-each-playwright-browser.js
//
// Node.js looks for a global package only in the directories that NODE_PATH
// names, so the variable has to be set as shown. The page is given to the
// browser as text, so the check needs no network. Exits 0 when every browser
// passes, 1 otherwise.

const { chromium, firefox, webkit } = require('@playwright/test');

const PAGE = `<p id="product"></p>
<script>document.getElementById('product').textContent = String(6 * 7);</script>`;

async function openPage(browserType) {
    const browser = await browserType.launch();
    try {
        const page = await browser.newPage();
        await page.setContent(PAGE);
        const text = await page.textContent('#product');
        if (text !== '42') {
            throw new Error(`the page's script wrote "${text}" and not "42"`);
        }
    } finally {
        await browser.close();
    }
}

(async () => {
    let failures = 0;
    for (const [name, browserType] of Object.entries({ chromium, firefox, webkit })) {
        try {
            await openPage(browserType);
            console.log(`ok    ${name} opens a page and runs its script`);
        } catch (error) {
            failures += 1;
            console.log(`FAIL  ${name} opens a page and runs its script`);
            console.log(`      ${String(error.message).split('\n').join('\n      ')}`);
        }
    }
    process.exit(failures === 0 ? 0 : 1);
})();
