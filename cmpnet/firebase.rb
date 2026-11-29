require 'net/http'
require 'uri'
require 'json'

module CMPNet
  class Firebase
    FB_H = 'changed-mp-default-' \
           'rtdb.firebaseio.com'

    def self.base_url
      u = ENV['FIREBASE_URL']
          .to_s.strip
      u = "https://#{FB_H}" \
        if u.empty?
      u.sub(%r{/+$}, '')
    end

    def self.auth_param
      s = ENV['FIREBASE_SECRET']
          .to_s.strip
      s.empty? ? '' : "?auth=#{s}"
    end

    def self.get(path)
      u = URI(
        "#{base_url}/#{path}" \
        ".json#{auth_param}"
      )
      r = Net::HTTP
          .get_response(u)
      return nil unless
        r.is_a?(Net::HTTPSuccess)
      JSON.parse(r.body)
    end

    def self.put(path, data)
      req(:put, path, data)
    end

    def self.patch(path, data)
      req(:patch, path, data)
    end

    def self.delete(path)
      req(:delete, path, nil)
    end

    def self.req(m, path, data)
      u = URI(
        "#{base_url}/#{path}" \
        ".json#{auth_param}"
      )
      h = Net::HTTP.new(
        u.host, u.port
      )
      h.use_ssl =
        (u.scheme == 'https')

      r = case m
          when :put
            Net::HTTP::Put.new(u)
          when :patch
            Net::HTTP::Patch.new(u)
          when :delete
            Net::HTTP::Delete.new(u)
          end

      if data
        r['Content-Type'] =
          'application/json'
        r.body = data.to_json
      end

      res = h.request(r)
      res.is_a?(
        Net::HTTPSuccess
      ) ? JSON.parse(res.body) : nil
    end
  end
end
