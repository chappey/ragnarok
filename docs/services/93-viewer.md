## 93 Answers as Pages: `userspace/lib/web/viewer`

- **93.1 What it does:** Makes a page of what a server sent. HTML stays as it is, a feed goes through `lib:web/feed`, a text comes behind `<plaintext>`, which nothing ends, and a picture gets a page of its own; without a type it looks at the first bytes. `put_html` writes text so that it means nothing else.
- **93.2 Who may have scripts:** `page_of` says `is_site` only for HTML that a site has sent as HTML. All that is made here can have in it what strangers wrote, such as the entries of a feed, and stands under the address of the site, so it never has scripts, whatever the user has turned on. That goes by where a page comes from and not by what is in it, so no filter has to find each way to write a script.
