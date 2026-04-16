<##############################################################################
#                                                                             #
# beep.psm1 - Kenneth Lopez (lopezk38) 2025                                   #
# 	- Exports BeepError, BeepWarning, and BeepSuccess commandlets             #
#                                                                             #
#   - BeepSuccess makes a nice tritone                                        #
#   - BeepError makes a low tritone                                           #
#	- BeepCriticalWarning makes an abrasive/piercing tritone                  #
#		                                                                      #
##############################################################################>

function BeepError
{
    for ($i = 0; $i -lt 3; $i++)
	{
        [console]::beep(200, 100);
    }
}

function BeepSuccess
{
	for ($i = 1; $i -lt 4; $i++)
	{
		[console]::beep(200 * $i, 100);
    }
}

function BeepCriticalWarning {
    for ($i = 0; $i -lt 3; $i++)
	{
        [console]::beep(3000,100)
    }
}

Export-ModuleMember -Function BeepError, BeepSuccess, BeepWarning;