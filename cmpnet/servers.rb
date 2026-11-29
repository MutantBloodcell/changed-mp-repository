module CMPNet
  class ServerRegistry
    SERVERS = {
      'main_1' => {
        id: 'main_1',
        name: 'Changed MP #1',
        max_players: 50,
        motd: 'Official Lobby'
      },
      'rp_1' => {
        id: 'rp_1',
        name: 'Changed MP #2',
        max_players: 30,
        motd: 'Chill & Roleplay'
      }
    }.freeze

    def initialize
      @rooms = {}
      SERVERS.each_key do |id|
        @rooms[id] = {}
      end
    end

    def list
      SERVERS.map do |id, meta|
        cnt = (@rooms[id] || {})
              .size
        meta.merge(online: cnt)
      end
    end

    def room(sid)
      @rooms[sid]
    end

    def valid_server?(sid)
      SERVERS.key?(sid)
    end
  end
end
