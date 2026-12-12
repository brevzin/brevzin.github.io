#!/usr/bin/env ruby
#
# Keep `pubdraft` posts out of sitemap.xml and homepage pagination so they
# remain accessible by direct URL without skewing page counts or getting
# indexed by search engines.
#
# Uses `:site, :post_read` so front matter (`pubdraft`) is already loaded
# before generators like `jekyll-paginate` and `jekyll-sitemap` run.

Jekyll::Hooks.register :site, :post_read do |site|
  site.posts.docs.each do |post|
    if post.data['pubdraft']
      post.data['sitemap'] = false
      post.data['hidden'] = true
    end
  end
end
