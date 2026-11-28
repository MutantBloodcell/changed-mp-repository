require "zlib"

module CMPNet
  MAGIC          = "CMP1".b
  VERSION        = 2
  OP_HELLO       = 0x01
  OP_WELCOME     = 0x02
  OP_PING        = 0x03
  OP_PONG        = 0x04
  OP_MOVE        = 0x10
  OP_WORLD_STATE = 0x11
  OP_CHAT        = 0x20
  OP_EVENT       = 0x21
  OP_ADMIN_CMD   = 0x30
  OP_KICK        = 0xFE
  OP_BYE         = 0xFF

  FLAG_RELIABLE   = 0x01
  FLAG_ACK        = 0x02
  FLAG_COMPRESSED = 0x04

  def self.json_encode(obj)
    return obj if obj.is_a?(String)
    return obj.to_json if obj.respond_to?(:to_json)
    if obj.is_a?(Hash)
      pairs = obj.map { |k, v| "\"#{k.to_s.gsub('"', '\"')}\":#{json_encode(v)}" }
      "{#{pairs.join(',')}}"
    elsif obj.is_a?(Array)
      "[#{obj.map { |v| json_encode(v) }.join(',')}]"
    elsif obj.is_a?(Numeric) || obj == true || obj == false
      obj.to_s
    elsif obj.nil?
      "null"
    else
      "\"#{obj.to_s.gsub('"', '\"')}\""
    end
  end

  def self.json_decode(str)
    s = str.to_s.strip
    return {} if s.empty?
    return ChangedMP.parse_json(s) if defined?(ChangedMP) && ChangedMP.respond_to?(:parse_json)
    return JSON.parse(s) if defined?(JSON)
    {}
  rescue => _e
    {}
  end

  def self.encode(opcode, payload = "", seq: 0, ack: 0, sid: 0, reliable: false, compress: true)
    raw = json_encode(payload).b
    flags = FLAG_ACK
    if compress && raw.bytesize > 96
      raw = Zlib::Deflate.deflate(raw, Zlib::BEST_SPEED)
      flags |= FLAG_COMPRESSED
    end
    flags |= FLAG_RELIABLE if reliable
    MAGIC + [opcode, flags, seq & 0xFFFF, ack & 0xFFFF, sid & 0xFFFF, raw.bytesize].pack("CCnnnn") + raw
  end

  def self.decode(buf)
    b = buf.to_s.b
    return nil if b.bytesize < 14 || b.byteslice(0, 4) != MAGIC
    opcode, flags, seq, ack, sid, plen = b.byteslice(4, 10).unpack("CCnnnn")
    return nil if b.bytesize < 14 + plen
    body = b.byteslice(14, plen)
    body = Zlib::Inflate.inflate(body) if (flags & FLAG_COMPRESSED) != 0
    {
      opcode: opcode,
      flags: flags,
      reliable: (flags & FLAG_RELIABLE) != 0,
      ack_included: (flags & FLAG_ACK) != 0,
      seq: seq,
      ack: ack,
      session_id: sid,
      body: body
    }
  rescue => _e
    nil
  end

  class Client
    attr_reader :session_id, :ping_ms

    def initialize
      @sock = nil
      @http_url = nil
      @connected = false
      @local_seq = 0
      @remote_seq = 0
      @session_id = 0
      @reliable_out = {}
      @ping_ms = 0
      @last_ping_ts = 0.0
    end

    def connected?; @connected; end

    def connect(target, port = 27015)
      close
      t = target.to_s.strip
      if t.start_with?("http://", "https://")
        @http_url = t.sub(%r{/+$}, "")
        @connected = true
      else
        require "socket"
        host = t.sub(%r{^cmp://}i, "").split(":").first
        p = t.include?(":") ? t.split(":").last.to_i : port.to_i
        @sock = UDPSocket.new
        @sock.connect(host, p)
        @connected = true
      end
      handshake!
    rescue => _e
      @connected = false
    end

    def handshake!
      send_packet(OP_HELLO, { user: ChangedMP.username, token: ChangedMP.token, ver: VERSION }, reliable: true)
    end

    def ping!
      @last_ping_ts = Time.now.to_f
      send_packet(OP_PING, { ts: @last_ping_ts })
    end

    def send_packet(opcode, payload = "", reliable: false)
      return false unless @connected
      @local_seq = (@local_seq + 1) & 0xFFFF
      seq = @local_seq
      frame = CMPNet.encode(opcode, payload, seq: seq, ack: @remote_seq, sid: @session_id, reliable: reliable)
      @reliable_out[seq] = { frame: frame, ts: Time.now.to_f } if reliable && @sock
      if @sock
        @sock.send(frame, 0)
        true
      elsif @http_url && defined?(ChangedMP)
        b64 = [frame].pack("m0")
        res = ChangedMP.request(:post, "#{@http_url}/v1/cmp/frame", "{\"frame\":\"#{b64}\"}")
        if res.is_a?(Hash) && res["frame"]
          pkt = CMPNet.decode(res["frame"].to_s.unpack1("m0"))
          handle_internal(pkt) if pkt
        elsif opcode != OP_HELLO && @session_id == 0
          handshake!
        end
        true
      else
        false
      end
    rescue => _e
      false
    end

    def tick
      return [] unless @sock && @connected
      now = Time.now.to_f
      @reliable_out.each_value do |entry|
        if now - entry[:ts] >= 0.12
          @sock.send(entry[:frame], 0) rescue nil
          entry[:ts] = now
        end
      end
      packets = []
      loop do
        data, _ = @sock.recvfrom_nonblock(4096)
        pkt = CMPNet.decode(data)
        next unless pkt
        @reliable_out.delete(pkt[:ack]) if pkt[:ack_included]
        @remote_seq = pkt[:seq] if ((pkt[:seq] - @remote_seq) & 0xFFFF) < 0x8000
        packets << pkt unless handle_internal(pkt)
      end
    rescue IO::WaitReadable, Errno::EWOULDBLOCK, Errno::EAGAIN
      packets
    rescue => _e
      packets
    end

    def close
      send_packet(OP_BYE, "") if @connected
      @sock.close rescue nil
      @sock = nil
      @http_url = nil
      @connected = false
      @reliable_out.clear
      @session_id = 0
    end

    private

    def handle_internal(pkt)
      case pkt[:opcode]
      when OP_WELCOME
        @session_id = pkt[:session_id]
        true
      when OP_PING
        send_packet(OP_PONG, pkt[:body])
        true
      when OP_PONG
        @ping_ms = ((Time.now.to_f - @last_ping_ts) * 1000.0).round if @last_ping_ts > 0
        true
      else
        false
      end
    end
  end
end
