#!/usr/bin/env ruby
#
# Check for changed posts
#
# Rather than spawning two `git` processes per post (which dominated rebuild
# time), read the history of `_posts` once per build with a single `git log`.

module PostsLastmod
  class << self
    attr_writer :info

    # Map of absolute post path => { count: commits touching it, date: last commit date }
    def info(site_source)
      @info ||= begin
        info = Hash.new { |h, k| h[k] = { count: 0, date: nil } }
        date = nil
        log = `git -C "#{site_source}" log --format="%x00%ad" --date=iso --name-only -- _posts`
        log.each_line(chomp: true) do |line|
          if line.start_with?("\0")
            date = line[1..]
          elsif !line.empty?
            entry = info[File.join(site_source, line)]
            entry[:count] += 1
            entry[:date] ||= date # log is newest-first
          end
        end
        info
      end
    end
  end
end

Jekyll::Hooks.register :site, :after_reset do |_site|
  PostsLastmod.info = nil
end

Jekyll::Hooks.register :posts, :post_init do |post|
  entry = PostsLastmod.info(post.site.source).fetch(post.path, nil)

  if entry && entry[:count] > 1
    post.data['last_modified_at'] = entry[:date]
  end
end
