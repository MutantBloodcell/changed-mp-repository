module CMPNet
  class ServerRegistry
    SERVERS = {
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
      @rooms = {}
      @fe = {}
      SERVERS.each do |id, meta|
        @rooms[id] = {}
        @fe[id] =
          meta[:filtering_enabled]
      end
    end

    def list
      SERVERS.map do |id, meta|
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
      SERVERS.key?(sid)
    end
  end
end
