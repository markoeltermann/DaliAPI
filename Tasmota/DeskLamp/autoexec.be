import webserver

var NIGHT_CT_K = 3000
var TWILIGHT_CT_K = 3429
var DAY_CT_K = 4000

class DaliSliders
  var dim
  var ct_k
  var min_ct_k
  var max_ct_k
  var warm_mirek
  var cool_mirek
  var night_ct_k
  var twilight_ct_k
  var day_ct_k
  var sunrise_minute
  var sunset_minute
  var sun_times_day
  var last_auto_minute
  var dim_query_attempts

  def init()
    self.min_ct_k = 3000
    self.max_ct_k = 4000
    self.warm_mirek = 370
    self.cool_mirek = 146
    self.night_ct_k = self.configured_ct_k("night", NIGHT_CT_K)
    self.twilight_ct_k = self.configured_ct_k("twilight", TWILIGHT_CT_K)
    self.day_ct_k = self.configured_ct_k("day", DAY_CT_K)
    self.dim = 50    # Default brightness (%)
    self.ct_k = self.twilight_ct_k
    self.sunrise_minute = nil
    self.sunset_minute = nil
    self.sun_times_day = -1
    self.last_auto_minute = -1
    self.dim_query_attempts = 0
  end

  def clamp_ct_k(k)
    var kv = int(k)
    if kv < self.min_ct_k kv = self.min_ct_k end
    if kv > self.max_ct_k kv = self.max_ct_k end
    return kv
  end

  def configured_ct_k(name, k)
    var requested = int(k)
    var valid = self.clamp_ct_k(requested)
    if valid != requested
      log("DaliSliders: configured " + name + " CT " + str(requested) + " K was clamped to " + str(valid) + " K", 2)
    end
    return valid
  end

  def k_to_mirek(k)
    var kv = self.clamp_ct_k(k)
    var ct_range = self.max_ct_k - self.min_ct_k
    var mirek_range = self.warm_mirek - self.cool_mirek
    return int(self.warm_mirek - ((kv - self.min_ct_k) * mirek_range) / ct_range)
  end

  def set_dim(percent)
    var p = int(percent)
    if p < 0 p = 0 end
    if p > 100 p = 100 end
    self.dim = p
    tasmota.cmd("DaliDimmer0 " + str(p))
  end

  def read_dim_from_lamp()
    var response = tasmota.cmd("DaliQuery 0x01,0xA0")
    if response == nil return false end
    var level = response.find("DaliQuery")
    if level == nil return false end

    var actual = int(level)
    if actual < 0 || actual > 254 return false end
    self.dim = int((actual * 100 + 127) / 254)
    return true
  end

  def set_ct_k(k)
    var kv = self.clamp_ct_k(k)
    self.ct_k = kv
    var m = self.k_to_mirek(kv)
    tasmota.cmd("Backlog DaliSend8 0xFF,0xE7," + str(m) + "; DaliSend8 0xFF,0xE2")
  end

  def parse_clock_minute(value)
    var parsed = tasmota.strptime(str(value), "%H:%M")
    if parsed == nil return nil end
    return parsed['hour'] * 60 + parsed['min']
  end

  def refresh_sun_times(day)
    var status = tasmota.cmd("Status 7")
    var timing = status.find("StatusTIM")
    if timing == nil
      log("DaliSliders: Status 7 did not return StatusTIM", 2)
      return false
    end

    var sunrise = self.parse_clock_minute(timing.find("Sunrise"))
    var sunset = self.parse_clock_minute(timing.find("Sunset"))
    if sunrise == nil || sunset == nil || sunset <= sunrise
      log("DaliSliders: sunrise/sunset unavailable; check Latitude and Longitude", 2)
      return false
    end

    self.sunrise_minute = sunrise
    self.sunset_minute = sunset
    self.sun_times_day = day
    return true
  end

  def scheduled_ct_at(minute)
    var daylight = minute >= self.sunrise_minute && minute < self.sunset_minute
    var evening = minute >= 480 && minute < 1320
    if daylight return self.day_ct_k end
    if evening return self.twilight_ct_k end
    return self.night_ct_k
  end

  def transition_ct(minute, center)
    var start = center - 15
    var finish = center + 15
    if minute < start || minute >= finish return nil end

    var before = self.scheduled_ct_at(center - 1)
    var after = self.scheduled_ct_at(center)
    if before == after return nil end

    return before + (after - before) * (minute - start) / 30
  end

  def automatic_ct(minute)
    var result = nil
    var boundaries = [self.sunrise_minute, self.sunset_minute, 480, 1320]
    for boundary : boundaries
      var candidate = self.transition_ct(minute, boundary)
      if candidate != nil && (result == nil || candidate < result)
        result = candidate
      end
    end
    if result == nil result = self.scheduled_ct_at(minute) end
    return int(result + 0.5)
  end

  def every_second()
    if self.dim_query_attempts < 5
      self.dim_query_attempts += 1
      if self.read_dim_from_lamp()
        self.dim_query_attempts = 5
      elif self.dim_query_attempts == 5
        log("DaliSliders: could not read brightness from lamp at short address 1", 2)
      end
    end

    var local_time = tasmota.rtc('local')
    var clock = tasmota.time_dump(local_time)
    var day = clock['year'] * 10000 + clock['month'] * 100 + clock['day']
    var minute_key = day * 1440 + clock['hour'] * 60 + clock['min']

    if minute_key == self.last_auto_minute return end
    if day != self.sun_times_day && !self.refresh_sun_times(day) return end

    var first_update = self.last_auto_minute == -1
    self.last_auto_minute = minute_key
    var minute = clock['hour'] * 60 + clock['min']
    var target = self.automatic_ct(minute)
    if first_update || target != self.ct_k
      self.set_ct_k(target)
    end
  end

  def web_add_main_button()
    var m = self.k_to_mirek(self.ct_k)
    var ct_range = self.max_ct_k - self.min_ct_k
    var mirek_range = self.warm_mirek - self.cool_mirek
    var html =
      "<div style='margin-top:8px'>" +
      "<div style='display:flex;justify-content:space-between;font-size:12px'>" +
      "<span>Brightness: <b id='dimv'>" + str(self.dim) + "</b>%</span></div>" +
      "<input type='range' min='0' max='100' value='" + str(self.dim) + "' " +
      "style='width:100%;background:linear-gradient(to right,#222,#fff)' " +
      "oninput=\"uDim(this.value)\" onchange=\"sDim(this.value)\">" +
      "</div>" +
      "<div style='margin-top:10px'>" +
      "<div style='display:flex;justify-content:space-between;font-size:12px'>" +
      "<span>CT: <b id='ctk'>" + str(self.ct_k) + "</b> K</span>" +
      "<span>Mirek: <b id='ctm'>" + str(m) + "</b></span></div>" +
      "<input type='range' min='" + str(self.min_ct_k) + "' max='" + str(self.max_ct_k) + "' value='" + str(self.ct_k) + "' " +
      "style='width:100%;background:linear-gradient(to right,#ffb347,#cfe2ff)' " +
      "oninput=\"uCT(this.value)\" onchange=\"sCT(this.value)\">" +
      "</div>" +
      "<script>" +
      "var dT=0,cT=0;" +
      "function sDim(v){fetch('/dimset?p='+v);}" +
      "function uDim(v){document.getElementById('dimv').innerText=v;" +
      "var n=Date.now();if(n-dT>100){dT=n;sDim(v);}}" +
      "function sCT(v){fetch('/ctset?k='+v);}" +
      "function uCT(v){document.getElementById('ctk').innerText=v;" +
      "document.getElementById('ctm').innerText=Math.round(" + str(self.warm_mirek) +
      "-((v-" + str(self.min_ct_k) + ")/" + str(ct_range) + ")*" + str(mirek_range) + ");" +
      "var n=Date.now();if(n-cT>400){cT=n;sCT(v);}}" +
      "</script>"
    webserver.content_send(html)
  end

  def handle_dimset()
    if !webserver.check_privileged_access() return nil end
    var p = webserver.arg("p")
    if p != ""
      self.set_dim(p)
      webserver.content_response(str(self.dim))
    else
      webserver.content_response("err")
    end
  end

  def handle_ctset()
    if !webserver.check_privileged_access() return nil end
    var k = webserver.arg("k")
    if k != ""
      self.set_ct_k(k)
      webserver.content_response(str(self.ct_k))
    else
      webserver.content_response("err")
    end
  end

  def web_add_handler()
    webserver.on("/dimset", / -> self.handle_dimset())
    webserver.on("/ctset", / -> self.handle_ctset())
  end
end

dali_sliders = DaliSliders()
tasmota.add_driver(dali_sliders)