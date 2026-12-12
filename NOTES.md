Here are some notes for when I inevitably need to update Chirpy again.

Additions / customizations on top of Chirpy:

* Avatar/favicon for Hannah (and social preview image)
* Prism 1.29 for syntax highlighting (JS, SCSS, HTML changes, copy-to-clipboard toolbar, C++20/26 keywords + reflection tokens)
* `series` support (`_includes/series.html`, `_includes/series-inline.html`, `_data/series.yml`)
* `pubdraft` support (`_plugins/pubdraft-hook.rb`, `assets/css/draft.css`, `noindex` meta tag, filtered from feed/search/pagination/tag counts)
* Performance plugins: `_plugins/posts-lastmod-hook.rb` (single `git log` per build) and `_plugins/related-posts.rb` (Ruby filter replacing Liquid scoring loop in `_includes/related-posts.html`)
* Topics vs C++ Standards split on `/tags/`
* Reading time + tag pills on homepage cards (`_layouts/home.html`)
* Google Analytics 4 only (removed legacy UA and duplicate include)
* Removing categories tab
