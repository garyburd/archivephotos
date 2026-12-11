-- Shared assertions for the unit tests. Run the tests from the repository
-- root: lua tests/{name}_test.lua

local T = { pass = 0, fail = 0 }

function T.eq(a, b, msg)
	if a == b then T.pass = T.pass + 1 else
		T.fail = T.fail + 1
		print(string.format('FAIL: %s\n  expected: %s\n  got:      %s', msg, tostring(b), tostring(a)))
	end
end

function T.has(s, sub, msg)
	T.eq(s:find(sub, 1, true) ~= nil, true, msg .. ' (' .. sub .. ')')
end

---Print the totals and exit, nonzero when a test failed.
function T.finish()
	print(string.format('%d passed, %d failed', T.pass, T.fail))
	os.exit(T.fail == 0 and 0 or 1)
end

return T
