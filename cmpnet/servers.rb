require_relative 'firebase'

module CMPNet
  class ServerRegistry
    BASE = {
      'main_1' => {
        id: 'main_1',
        name: 'Changed MP #1',
        max_players: 50,
        motd: 'Official Lobby',
        filtering_enabled: true
      },
      'mod_1' => {
        id: 'mod_1',
        name: 'Changed MP #2 [Mods]',
        max_players: 30,
        motd: 'FE OFF - Mod Sandbox',
        filtering_enabled: false
      }
    }.freeze

    def initialize
      @servers = {}
      @rooms = {}
      @fe = {}
      BASE.each do |id, meta|
        @servers[id] = meta.dup
        @rooms[id] = {}
        @fe[id] =
          meta[:filtering_enabled]
      end
      load_custom
    end

    def load_custom
      data = Firebase.get(
        'custom_servers'
      )
      return unless
        data.is_a?(Hash)
      data.each do |id, m|
        next unless m.is_a?(Hash)
        @servers[id] = {
          id: id,
          name: m['name'].to_s,
          max_players:
            (m['max_players'] ||
             30).to_i,
          motd: m['motd'].to_s,
          filtering_enabled:
            m['filtering_enabled'] ==
              true
        }
        @rooms[id] ||= {}
        @fe[id] =
          @servers[id][
            :filtering_enabled
          ]
      end
    rescue Exception
    end

    def create_server(
      owner, name, fe_on
    )
      clean = name.to_s.strip
      if clean.length < 3 ||
         clean.length > 24
        return {
          ok: false,
          error: 'Name 3-24 chars'
        }
      end
      id = "srv_#{Time.now.to_i}"
      meta = {
        id: id,
        name: clean,
        max_players: 30,
        motd: "Host: #{owner}",
        filtering_enabled:
          (fe_on == true)
      }
      @servers[id] = meta
      @rooms[id] = {}
      @fe[id] =
        meta[:filtering_enabled]
      Firebase.put(
        "custom_servers/#{id}",
        meta
      )
      { ok: true, server: meta }
    end

    def list
      @servers.map do |id, meta|
        cnt = (@rooms[id] || {})
              .size
        meta.merge(
          online: cnt,
          filtering_enabled:
            @fe[id]
        )
      end
    end

    def fe_enabled?(sid)
      @fe[sid] == true
    end

    def set_fe(sid, val)
      return false unless
        valid_server?(sid)
      @fe[sid] = (val == true)
      true
    end

    def room(sid)
      @rooms[sid]
    end

    def valid_server?(sid)
      @servers.key?(sid)
    end
  end
end
