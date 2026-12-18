--- Exophase is turned off (ADR-0137, 2026-12-17). www.exophase.com answers every plain request with a Cloudflare
--- JavaScript challenge (403 "Just a moment..."): the profile page (sign-in) and the game pages (the award lists) are out
--- of reach of a backend. api.exophase.com still answers, but it has no award list, so nothing is fetched from Exophase.
--- Lists the user already has stay as stored and keep showing; no code reads Exophase again until ENABLED is true.
--- To turn it back on (an official API, or a way through): set ENABLED to true here and EXOPHASE_ENABLED in
--- frontend/third-party/exophase-switch.ts, then re-run the Exophase tests and the live probes in the Exophase plan.

local M = {}

M.ENABLED = false
M.REASON = "disabled"
M.MESSAGE = "Exophase is turned off: its site now blocks automated requests. Lists already linked keep showing."

local said = false

--- True when Exophase may be called. The first refusal of a session leaves one log line (the sensor of guardrail "a
--- failure must leave a log line"); later ones are silent so a library sweep does not flood the log.
function M.on(where)
  if M.ENABLED then return true end
  if not said then
    said = true
    pcall(function()
      require("logger"):info("[store:exophase] off (ADR-0137): no Exophase request is made; first asked by " .. tostring(where or "?"))
    end)
  end
  return false
end

function M._reset() said = false end

return M
