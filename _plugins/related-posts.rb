#!/usr/bin/env ruby
#
# Compute related posts in Ruby rather than Liquid.
#
# This mirrors the scoring that used to live in _includes/related-posts.html:
# every post shares the `c++` tag and category, so the Liquid version scored
# every post against every other post on each build, which was slow.

module Jekyll
  module RelatedPostsFilter
    TAG_SCORE = 1
    CATEGORY_SCORE = 0.5

    def related_posts(page, total = 3)
      site = @context.registers[:site]
      tags = Array(page['tags'])
      categories = Array(page['categories'])

      # Candidates: posts sharing a category or tag (each list newest first),
      # de-duplicated, then reversed.
      candidates = (categories.flat_map { |c| site.categories[c] || [] } +
                    tags.flat_map { |t| site.tags[t] || [] }).uniq.reverse

      scored = []
      candidates.each_with_index do |post, i|
        next if post.url == page['url']
        next if post.data['pubdraft']

        score = 0
        Array(post.data['tags']).each { |t| score += TAG_SCORE if tags.include?(t) }
        Array(post.data['categories']).each { |c| score += CATEGORY_SCORE if categories.include?(c) }

        # The Liquid version sorted "score:index" strings, so keep that ordering.
        scored << "#{score}:#{i}" if score > 0
      end

      scored.sort.reverse.first(total).map { |s| candidates[s.split(':').last.to_i] }
    end
  end
end

Liquid::Template.register_filter(Jekyll::RelatedPostsFilter)
