require_relative 'protocol'
require_relative 'auth'

module CMPNet
  class RealtimeHandler
    RANK = {
      'player' => 0,
      'admin'  => 1,
      'dev'    => 2,
      'system' => 3
    }.freeze

    def initialize(reg)
      @reg = reg
      @clients = {}
    end

    def handle(ws)
      @clients[ws] = {
        authed: false,
        server_id: nil,
        map_id: 0,
        x: 0, y: 0, dir: 2
      }

      ws.on :message do |ev|
        pkt = CMPNet.decode(
          ev.data
        )
        next unless pkt
        op, pay = pkt
        on_pkt(ws, op, pay)
      end

      ws.on :close do
        disconnect(ws)
      end
    end

    private

    def send_pkt(ws, op, p = {})
      bytes = CMPNet.encode(
        op, p
      ).bytes
      ws.send(bytes)
    end

    def on_pkt(ws, op, pay)
      st = @clients[ws]
      return unless st

      case op
      when Opcode::PING
        send_pkt(
          ws, Opcode::PONG,
          { t: pay[:t] }
        )

      when Opcode::HANDSHAKE
        u = Auth.verify_token(
          pay[:token]
        )
        unless u
          send_pkt(
            ws, Opcode::ERROR,
            { message: 'Bad auth' }
          )
          ws.close
          return
        end
        st.merge!(
          authed: true,
          username: u[:username],
          key: u[:key],
          role: u[:role]
        )
        send_pkt(
          ws, Opcode::HANDSHAKE,
          {
            ok: true,
            username: u[:username],
            role: u[:role],
            servers: @reg.list
          }
        )

      when Opcode::SERVER_LIST
        return unless st[:authed]
        send_pkt(
          ws, Opcode::SERVER_LIST,
          { servers: @reg.list }
        )

      when Opcode::JOIN_SERVER
        return unless st[:authed]
        sid = pay[:server_id].to_s
        unless @reg.valid_server?(
          sid
        )
          send_pkt(
            ws, Opcode::ERROR,
            { message: 'Bad server' }
          )
          return
        end
        leave_server(ws)
        st[:server_id] = sid
        @reg.room(sid)[ws] = st
        fe = @reg.fe_enabled?(sid)
        send_pkt(
          ws, Opcode::JOIN_SERVER,
          {
            ok: true,
            server_id: sid,
            filtering_enabled: fe
          }
        )
        n = st[:username]
        bcast_srv(
          sid, Opcode::SYSTEM_MSG,
          {
            role: 'system',
            text: "#{n} joined."
          }
        )

      when Opcode::MAP_CHANGE
        return unless in_srv?(st)
        old = st[:map_id]
        st[:map_id] =
          pay[:map_id].to_i
        st[:x] = pay[:x].to_i
        st[:y] = pay[:y].to_i
        st[:dir] = pay[:dir].to_i
        bcast_map(
          st[:server_id], old,
          Opcode::PLAYER_LEAVE,
          {
            username: st[:username]
          },
          ws
        )

      when Opcode::PLAYER_MOVE
        return unless in_srv?(st)
        sid = st[:server_id]
        fe = @reg.fe_enabled?(sid)
        rk = RANK[st[:role]] || 0

        st[:map_id] =
          pay[:map_id].to_i \
          if pay[:map_id]
        st[:x] = pay[:x].to_i
        st[:y] = pay[:y].to_i
        st[:dir] = pay[:dir].to_i
        st[:pat] =
          pay[:pattern].to_i
        st[:cname] =
          pay[:char_name].to_s
        st[:cidx] =
          pay[:char_index].to_i

        # If FE is ON, strip mod_data
        # unless user is admin/dev/sys
        mdata = (!fe || rk >= 1) ?
          pay[:mod_data] : nil

        bcast_map(
          sid,
          st[:map_id],
          Opcode::PLAYER_MOVE,
          {
            username: st[:username],
            role: st[:role],
            x: st[:x],
            y: st[:y],
            dir: st[:dir],
            pattern: st[:pat],
            char_name: st[:cname],
            char_index: st[:cidx],
            mod_data: mdata
          },
          ws
        )

      when Opcode::MOD_EVENT
        return unless in_srv?(st)
        sid = st[:server_id]
        fe = @reg.fe_enabled?(sid)
        rk = RANK[st[:role]] || 0
        # When FE is ON, custom .rb
        # mod events stay client-side
        # (blocked from broadcasting)
        if fe && rk < 1
          return
        end
        bcast_map(
          sid,
          st[:map_id],
          Opcode::MOD_EVENT,
          {
            username: st[:username],
            role: st[:role],
            mod: pay[:mod].to_s,
            event: pay[:event].to_s,
            data: pay[:data]
          },
          ws
        )

      when Opcode::CHAT_MSG
        return unless in_srv?(st)
        txt = pay[:text]
              .to_s.strip
        return if txt.empty?

        if txt.start_with?('/')
          on_cmd(ws, st, txt)
        else
          bcast_srv(
            st[:server_id],
            Opcode::CHAT_MSG,
            {
              username:
                st[:username],
              role: st[:role],
              text: txt
            }
          )
        end
      end
    end

    def on_cmd(ws, st, txt)
      pts = txt.split(' ')
      cmd = pts.downcase
      rk = RANK[st[:role]] || 0
      sid = st[:server_id]

      case cmd
      when '/fe'
        if rk < 2
          return sys_msg(
            ws, 'Dev/Sys required.'
          )
        end
        arg = pts.to_s.downcase
        if arg != 'on' &&
           arg != 'off'
          cur = @reg.fe_enabled?(sid)
          return sys_msg(
            ws,
            "FE is #{cur ? 'ON' : 'OFF'}"
          )
        end
        val = (arg == 'on')
        @reg.set_fe(sid, val)
        bcast_srv(
          sid, Opcode::FE_STATE,
          {
            filtering_enabled: val
          }
        )
        bcast_srv(
          sid, Opcode::SYSTEM_MSG,
          {
            role: 'system',
            text: "FE set #{arg.upcase}"
          }
        )

      when '/announce'
        if rk < 1
          return sys_msg(
            ws, 'Denied.'
          )
        end
        msg = pts[1..-1].join(' ')
        bcast_srv(
          sid, Opcode::SYSTEM_MSG,
          {
            role: 'system',
            text: "[NEWS] #{msg}"
          }
        )

      when '/kick'
        if rk < 1
          return sys_msg(
            ws, 'Denied.'
          )
        end
        tgt = pts.to_s
        tws = find_ws(sid, tgt)
        if tws
          send_pkt(
            tws, Opcode::ERROR,
            { message: 'Kicked' }
          )
          tws.close
          bcast_srv(
            sid,
            Opcode::SYSTEM_MSG,
            {
              role: 'system',
              text: "#{tgt} kicked"
            }
          )
        end

      when '/ban'
        if rk < 1
          return sys_msg(
            ws, 'Denied.'
          )
        end
        tgt = pts.to_s
        if Auth.ban_user(tgt, true)
          tws = find_ws(sid, tgt)
          tws&.close
          bcast_srv(
            sid,
            Opcode::SYSTEM_MSG,
            {
              role: 'system',
              text: "#{tgt} banned"
            }
          )
        end

      when '/setrole'
        if rk < 2
          return sys_msg(
            ws, 'Dev required.'
          )
        end
        tgt = pts.to_s
        nr = pts.to_s.downcase
        if Auth.set_role(tgt, nr)
          tws = find_ws(sid, tgt)
          @clients[tws][:role] =
            nr if tws
          sys_msg(
            ws,
            "#{tgt} -> #{nr}"
          )
        end
      else
        sys_msg(
          ws, "Unknown: #{cmd}"
        )
      end
    end

    def sys_msg(ws, t)
      send_pkt(
        ws, Opcode::SYSTEM_MSG,
        { role: 'system', text: t }
      )
    end

    def in_srv?(st)
      st[:authed] && st[:server_id]
    end

    def find_ws(sid, name)
      rm = @reg.room(sid) || {}
      rm.each do |cws, st|
        if st[:username]
           .casecmp?(name)
          return cws
        end
      end
      nil
    end

    def bcast_srv(sid, op, p, ex = nil)
      rm = @reg.room(sid) || {}
      rm.each_key do |cws|
        next if cws == ex
        send_pkt(cws, op, p)
      end
    end

    def bcast_map(sid, mid, op, p, ex = nil)
      rm = @reg.room(sid) || {}
      rm.each do |cws, st|
        next if cws == ex ||
                st[:map_id] != mid
        send_pkt(cws, op, p)
      end
    end

    def leave_server(ws)
      st = @clients[ws]
      return unless st &&
                    st[:server_id]
      sid = st[:server_id]
      @reg.room(sid)&.delete(ws)
      bcast_map(
        sid, st[:map_id],
        Opcode::PLAYER_LEAVE,
        {
          username: st[:username]
        },
        ws
      )
      st[:server_id] = nil
    end

    def disconnect(ws)
      leave_server(ws)
      @clients.delete(ws)
    end
  end
end


  module CMPNet
    class HttpRelay
      RANK = {
        'player' => 0,
        'admin'  => 1,
        'dev'    => 2,
        'system' => 3
      }.freeze

      def initialize(reg)
        @reg = reg
        @sessions = {}
      end

      def push_in(tok, pkts)
        u = Auth.verify_token(tok)
        return nil unless u
        ukey = u[:username].to_s.downcase
      st = (@sessions[ukey] ||= {
          :user => u,
          :sid => nil,
          :map => 2,
          :x => 9, :y => 21,
          :dir => 2,
          :out => [],
          :seen => Time.now.to_i
        })
        st[:seen] = Time.now.to_i
        cleanup_stale
        pkts.each do |pkt|
          op = pkt["op"].to_i
          pay = pkt["d"] || {}
          handle_pkt(
            tok, st, op, pay
          )
        end
        msgs = st[:out].dup
        st[:out].clear
        {
          "ok" => true,
          "username" =>
            u[:username],
          "role" => u[:role],
          "servers" =>
            list_with_http,
          "roster" =>
            roster_for(st[:sid]),
          "packets" => msgs
        }
      end

      def cleanup_stale
        cut = Time.now.to_i - 20
        @sessions.delete_if do

          |_, s|
          s[:seen] < cut
        end
      end

      def list_with_http
        @reg.list.map do |srv|
          sid = srv[:id]
          hc = @sessions.count do

            |_, s|
            s[:sid] == sid
          end
          srv.merge(
            online:
              srv[:online] + hc
          )
        end
      end

      def roster_for(sid)
        return [] unless sid
        list = []
        @sessions.each_value do

          |s|
          next unless
            s[:sid] == sid
          u = s[:user]
          list << {
            "username" =>
              u[:username],
            "role" => u[:role],
            "map_id" => s[:map]
          }
        end
        list.sort_by do |p|
          -(RANK[p["role"]] || 0)
        end
      end

      def handle_pkt(
        tok, st, op, d
      )
        sid = st[:sid]
        u = st[:user]
        case op
        when Opcode::SERVER_LIST
          q(st,
            Opcode::SERVER_LIST,
            {
              "servers" =>
                list_with_http
            })
        when Opcode::JOIN_SERVER
          nsid =
            d["server_id"].to_s
          if @reg.valid_server?(
            nsid
          )
            st[:sid] = nsid
            fe = @reg.fe_enabled?(
              nsid
            )
            q(st,
              Opcode::JOIN_SERVER,
              {
                "ok" => true,
                "server_id" =>
                  nsid,
                "filtering_enabled" =>
                  fe
              })
            bcast(nsid,
              Opcode::SYSTEM_MSG,
              {
                "role" => "system",
                "text" =>
                  "#{u[:username]}" \
                  " joined."
              })
          end
when Opcode::LEAVE_SERVER
  if sid
    rsn =
      d["reason"].to_s
    msg = rsn.empty? ?
      "#{u[:username]}" \
      " left." :
      "#{u[:username]}" \
      " #{rsn}"
    bcast(sid,
      Opcode::SYSTEM_MSG,
      {
        "role" => "system",
        "text" => msg
      }, tok)
    bcast_map(sid,
      st[:map],
      Opcode::PLAYER_LEAVE,
      {
        "username" =>
          u[:username]
      }, tok)
    st[:sid] = nil
  end
when Opcode::SWITCH_SYNC
  return unless sid
  sw_id =
    d["switch_id"].to_i
  val =
    (d["val"] == true)
  if sw_id > 0
    bcast(sid,
      Opcode::SWITCH_SYNC,
      {
        "switch_id" =>
          sw_id,
        "val" => val
      }, tok)
  end
when Opcode::MAP_CHANGE
          st[:map] =
            d["map_id"].to_i
          st[:x] = d["x"].to_i
          st[:y] = d["y"].to_i
          st[:dir] = d["dir"].to_i
        when Opcode::PLAYER_MOVE
          return unless sid
          st[:map] =
            d["map_id"].to_i
          st[:x] = d["x"].to_i
          st[:y] = d["y"].to_i
          st[:dir] = d["dir"].to_i
          bcast_map(sid,
            st[:map],
            Opcode::PLAYER_MOVE,
            {
              "username" =>
                u[:username],
              "role" => u[:role],
              "x" => st[:x],
              "y" => st[:y],
              "dir" => st[:dir],
              "pattern" =>
                d["pattern"].to_i,
              "char_name" =>
                d["char_name"].to_s,
              "char_index" =>
                d["char_index"].to_i
            }, tok)
        when Opcode::CHAT_MSG
          return unless sid
          txt =
            d["text"].to_s.strip
          return if txt.empty?
          if txt.start_with?('/')
            on_cmd(st, txt)
          else
            bcast(sid,
              Opcode::CHAT_MSG,
              {
                "username" =>
                  u[:username],
                "role" => u[:role],
                "text" => txt
              })
          end
        end
      end

      def on_cmd(st, txt)
        pts = txt.split(' ')
        cmd = pts.downcase
        u = st[:user]
        rk = RANK[u[:role]] || 0
        sid = st[:sid]

        case cmd
        when '/announce'
          if rk < 1
            return sys(
              st, 'Denied.'
            )
          end
          msg =
            pts[1..-1].join(' ')
          bcast(sid,
            Opcode::SYSTEM_MSG,
            {
              "role" => "system",
              "text" =>
                "[NEWS] #{msg}"
            })
        when '/kick'
          if rk < 1
            return sys(
              st, 'Denied.'
            )
          end
          tgt = pts.to_s
          @sessions.delete_if do

            |_, s|
            s[:user][:username]
              .casecmp?(tgt)
          end
          bcast(sid,
            Opcode::SYSTEM_MSG,
            {
              "role" => "system",
              "text" =>
                "#{tgt} kicked"
            })
        when '/ban'
          if rk < 1
            return sys(
              st, 'Denied.'
            )
          end
          tgt = pts.to_s
          if Auth.ban_user(
            tgt, true
          )
            @sessions.delete_if do

              |_, s|
              s[:user][:username]
                .casecmp?(tgt)
            end
            bcast(sid,
              Opcode::SYSTEM_MSG,
              {
                "role" => "system",
                "text" =>
                  "#{tgt} banned"
              })
          end
        when '/setrole'
          if rk < 2
            return sys(
              st,
              'System/Dev only.'
            )
          end
          tgt = pts.to_s
          nr = pts.to_s.downcase
          if Auth.set_role(
            tgt, nr
          )
            @sessions.each_value do

              |s|
              if s[:user][:username]
                 .casecmp?(tgt)
                s[:user][:role] =
                  nr
              end
            end
            sys(st,
              "#{tgt} -> #{nr}"
            )
          else
            sys(st,
              'Bad user/role'
            )
          end
        when '/fe'
          if rk < 2
            return sys(
              st,
              'System/Dev only.'
            )
          end
          arg = pts.to_s.downcase
          if arg == 'on' ||
             arg == 'off'
            v = (arg == 'on')
            @reg.set_fe(sid, v)
            bcast(sid,
              Opcode::FE_STATE,
              {
                "filtering_enabled" =>
                  v
              })
            bcast(sid,
              Opcode::SYSTEM_MSG,
              {
                "role" => "system",
                "text" =>
                  "FE #{arg.upcase}"
              })
          end
        else
          sys(st,
            "Unknown: #{cmd}"
          )
        end
      end

      def sys(st, t)
        q(st, Opcode::SYSTEM_MSG,
          {
            "role" => "system",
            "text" => t
          })
      end

      def q(st, op, d)
        st[:out] << {
          "op" => op, "d" => d
        }
      end

      def bcast(
        sid, op, d, ex = nil
      )
        @sessions.each do |t, s|
          next if t == ex ||
                  s[:sid] != sid
          q(s, op, d)
        end
      end

      def bcast_map(
        sid, mid, op, d, ex = nil
      )
        @sessions.each do |t, s|
          next if t == ex ||
                  s[:sid] != sid ||
                  s[:map] != mid
          q(s, op, d)
        end
      end
    end
  end

module CMPNet
  class HttpRelay
    RANK = {
      'player' => 0,
      'admin'  => 1,
      'dev'    => 2,
      'system' => 3
    }.freeze

    def initialize(reg)
      @reg = reg
      @sessions = {}
      @kicked = {}
      @banned = {}
    end

    def push_in(tok, pkts)
      if @banned[tok]
        b = @banned.delete(tok)
        return {
          "ok" => false,
          "banned" => true,
          "reason" => b[:reason],
          "ban_until" => b[:ban_until],
          "duration" => b[:duration]
        }
      end

      if @kicked[tok]
        k = @kicked.delete(tok)
        return {
          "ok" => true,
          "packets" => [{
            "op" => Opcode::KICKED,
            "d" => { "reason" => k }
          }]
        }
      end

      u = Auth.verify_token(tok)
      return nil unless u
      if u[:banned]
        return {
          "ok" => false,
          "banned" => true,
          "reason" => u[:reason],
          "ban_until" => u[:ban_until],
          "duration" => u[:duration]
        }
      end

      st = (@sessions[tok] ||= {
        :user => u, :sid => nil,
        :map => 2, :x => 9, :y => 21,
        :dir => 2, :out => [],
        :seen => Time.now.to_i
      })
      st[:seen] = Time.now.to_i
      cleanup_stale
      pkts.each do |pkt|
        handle_pkt(tok, st,
          pkt["op"].to_i,
          pkt["d"] || {})
      end
      msgs = st[:out].dup
      st[:out].clear
      {
        "ok" => true,
        "username" => u[:username],
        "role" => u[:role],
        "servers" => list_with_http,
        "roster" => roster_for(st[:sid]),
        "packets" => msgs
      }
    end
    def cleanup_stale
      cut = Time.now.to_i - 6
      @sessions.delete_if { |_, s| s[:seen] < cut }
    end

    def list_with_http
      cleanup_stale
      @reg.list.map do |srv|
        sid = srv[:id]
        now = Time.now.to_i
        hc = @sessions.count { |_, s| s[:sid] == sid && (now - s[:seen]) <= 6 }
        srv.merge(online: srv[:online] + hc)
      end
    end

    def roster_for(sid)
      return [] unless sid
      list = []
      @sessions.each_value do |s|
        next unless s[:sid] == sid
        u = s[:user]
        list << {
          "username" => u[:username],
          "role" => u[:role],
          "map_id" => s[:map]
        }
      end
      list.sort_by { |p| -(RANK[p["role"]] || 0) }
    end

    def handle_pkt(tok, st, op, d)
      sid = st[:sid]
      u = st[:user]
      case op
      when Opcode::SERVER_LIST
        q(st, Opcode::SERVER_LIST,
          { "servers" => list_with_http })
      when Opcode::JOIN_SERVER
        nsid = d["server_id"].to_s
        if @reg.valid_server?(nsid)
          st[:sid] = nsid
          fe = @reg.fe_enabled?(nsid)
          q(st, Opcode::JOIN_SERVER, {
            "ok" => true, "server_id" => nsid,
            "filtering_enabled" => fe
          })
          bcast(nsid, Opcode::SYSTEM_MSG, {
            "role" => "system",
            "text" => "#{u[:username]} joined."
          })
        end
      when Opcode::LEAVE_SERVER
        if sid
          rsn = d["reason"].to_s
          msg = rsn.empty? ?
            "#{u[:username]} left." :
            "#{u[:username]} #{rsn}"
          bcast(sid, Opcode::SYSTEM_MSG,
            { "role" => "system", "text" => msg }, tok)
          bcast_map(sid, st[:map],
            Opcode::PLAYER_LEAVE,
            { "username" => u[:username] }, tok)
          st[:sid] = nil
        end
      when Opcode::SWITCH_SYNC
        return unless sid
        sw_id = d["switch_id"].to_i
        if sw_id > 0
          bcast(sid, Opcode::SWITCH_SYNC, {
            "switch_id" => sw_id,
            "val" => (d["val"] == true)
          }, tok)
        end
      when Opcode::MAP_CHANGE
        st[:map] = d["map_id"].to_i
        st[:x] = d["x"].to_i
        st[:y] = d["y"].to_i
        st[:dir] = d["dir"].to_i
      when Opcode::PLAYER_MOVE
        return unless sid
        st[:map] = d["map_id"].to_i
        st[:x] = d["x"].to_i
        st[:y] = d["y"].to_i
        st[:dir] = d["dir"].to_i
        bcast_map(sid, st[:map],
          Opcode::PLAYER_MOVE, {
            "username" => u[:username],
            "role" => u[:role],
            "x" => st[:x], "y" => st[:y],
            "dir" => st[:dir],
            "pattern" => d["pattern"].to_i,
            "char_name" => d["char_name"].to_s,
            "char_index" => d["char_index"].to_i
          }, tok)
      when Opcode::CHAT_MSG
        return unless sid
        txt = d["text"].to_s.strip
        return if txt.empty?
        if txt.start_with?('/')
          on_cmd(st, txt)
        else
          bcast(sid, Opcode::CHAT_MSG, {
            "username" => u[:username],
            "role" => u[:role],
            "text" => txt
          })
        end
      end
    end
    def on_cmd(st, txt)
      pts = txt.split(' ')
      cmd = pts.downcase
      u = st[:user]
      rk = RANK[u[:role]] || 0
      sid = st[:sid]

      case cmd
      when '/announce'
        return sys(st, 'Denied.') if rk < 1
        msg = pts[1..-1].join(' ')
        bcast(sid, Opcode::SYSTEM_MSG,
          { "role" => "system", "text" => "[NEWS] #{msg}" })
      when '/kick'
        return sys(st, 'Denied.') if rk < 1
        tgt = pts.to_s
        return sys(st, 'Usage: /kick <user> [reason]') if tgt.empty?
        rsn = pts[2..-1].to_a.join(' ')
        rsn = 'Kicked by staff' if rsn.empty?
        kick_user(sid, tgt, rsn)
      when '/ban'
        return sys(st, 'Denied.') if rk < 1
        tgt = pts.to_s
        dur = pts.to_s
        return sys(st, 'Usage: /ban <u> <2h|7d|perm> [rsn]') if tgt.empty? || dur.empty?
        rsn = pts[3..-1].to_a.join(' ')
        info = Auth.ban_user(tgt, dur, rsn)
        info ? ban_online(sid, info) : sys(st, 'Bad user/dur')
      when '/setrole'
        return sys(st, 'System/Dev only.') if rk < 2
        tgt = pts.to_s
        nr = pts.to_s.downcase
        if Auth.set_role(tgt, nr)
          @sessions.each_value { |s| s[:user][:role] = nr if s[:user][:username].casecmp?(tgt) }
          sys(st, "#{tgt} -> #{nr}")
        else
          sys(st, 'Bad user/role')
        end
      when '/fe'
        return sys(st, 'System/Dev only.') if rk < 2
        arg = pts.to_s.downcase
        if arg == 'on' || arg == 'off'
          v = (arg == 'on')
          @reg.set_fe(sid, v)
          bcast(sid, Opcode::FE_STATE, { "filtering_enabled" => v })
          bcast(sid, Opcode::SYSTEM_MSG, { "role" => "system", "text" => "FE #{arg.upcase}" })
        end
      else
        sys(st, "Unknown: #{cmd}")
      end
    end

    def kick_user(sid, tgt, rsn)
      found = nil
      @sessions.each { |t, s| (found = [t, s]; break) if s[:user][:username].casecmp?(tgt) }
      name = tgt
      if found
        t, s = found
        name = s[:user][:username]
        @kicked[t] = rsn
        @sessions.delete(t)
        bcast_map(sid, s[:map], Opcode::PLAYER_LEAVE, { "username" => name })
      end
      bcast(sid, Opcode::SYSTEM_MSG, { "role" => "system", "text" => "#{name} was kicked (#{rsn})." })
    end

    def ban_online(sid, info)
      name = info[:username]
      @sessions.each do |t, s|
        if s[:user][:username].casecmp?(name)
          @banned[t] = info
          @sessions.delete(t)
          bcast_map(sid, s[:map], Opcode::PLAYER_LEAVE, { "username" => name })
          break
        end
      end
      bcast(sid, Opcode::SYSTEM_MSG, { "role" => "system", "text" => "#{name} was banned (#{info[:duration]}): #{info[:reason]}" })
    end

    def sys(st, t); q(st, Opcode::SYSTEM_MSG, { "role" => "system", "text" => t }); end
    def q(st, op, d); st[:out] << { "op" => op, "d" => d }; end
    def bcast(sid, op, d, ex = nil); @sessions.each { |t, s| q(s, op, d) unless t == ex || s[:sid] != sid }; end
    def bcast_map(sid, mid, op, d, ex = nil); @sessions.each { |t, s| q(s, op, d) unless t == ex || s[:sid] != sid || s[:map] != mid }; end
  end
end
