/++
	loanamort — fixed-rate loan amortization math in pure D.

	Every installment loan — a mortgage, an auto loan, a personal loan — is a
	fully-amortizing, fixed-rate loan: a constant monthly payment that, over the
	term, pays the interest accruing on the balance and retires the principal.
	This library computes the numbers a borrower actually cares about:

	$(UL
		$(LI `monthlyPayment` — the level payment on a fully-amortizing loan.)
		$(LI `amortizationSchedule` — the per-period interest / principal split.)
		$(LI `totalInterest` — lifetime interest paid over the whole term.)
		$(LI `remainingBalance` — principal still owed after N payments.)
		$(LI `payoffWithExtra` — months and interest saved by paying extra.))

	Everything is `@safe pure` and dependency-free. Interest is computed with the
	standard amortization formula
	`payment = P·r·(1+r)^n / ((1+r)^n − 1)`, matching the worked examples used at
	https://assetloancalculator.com.

	License: MIT
+/
module loanamort;

import std.math : pow, isFinite;

/++
	One row of an amortization schedule: what a single scheduled payment does.
+/
struct AmortRow
{
	int period;              /// 1-based payment number.
	double payment;          /// total scheduled payment this period.
	double interest;         /// portion applied to interest.
	double principal;        /// portion applied to principal.
	double remainingBalance; /// principal still owed after this payment.
}

/++
	The result of accelerating a loan by paying a fixed extra amount each month.
+/
struct PayoffResult
{
	int months;            /// number of payments made until the loan is retired.
	double totalInterest;  /// total interest paid under the accelerated schedule.
	double totalPaid;      /// total of every payment (principal + interest).
}

/++
	Monthly payment for a fully-amortizing, fixed-rate loan.

	Params:
		principal = loan amount in currency units (e.g. 300000).
		annualRatePct = nominal annual interest rate, in percent (e.g. 6.5).
		termMonths = amortization term in months (e.g. 360 for 30 years).

	Returns: the level monthly payment. A zero interest rate degrades to a
	         straight-line `principal / termMonths`.
+/
double monthlyPayment(double principal, double annualRatePct, int termMonths) @safe pure
in (principal >= 0, "principal must be non-negative")
in (termMonths > 0, "termMonths must be positive")
{
	immutable r = (annualRatePct / 100.0) / 12.0;
	if (r == 0.0)
		return principal / termMonths;
	immutable factor = pow(1.0 + r, termMonths);
	return principal * (r * factor) / (factor - 1.0);
}

/++
	Full amortization schedule: one `AmortRow` per scheduled payment, showing how
	each payment splits between interest and principal as the balance declines.

	The final row's payment is adjusted so the ending balance lands exactly on
	zero (absorbing the rounding drift inherent in a level payment).

	Params:
		principal = loan amount.
		annualRatePct = nominal annual interest rate, in percent.
		termMonths = amortization term in months.

	Returns: an array of `termMonths` rows, in payment order.
+/
AmortRow[] amortizationSchedule(double principal, double annualRatePct,
                                int termMonths) @safe pure
in (principal >= 0, "principal must be non-negative")
in (termMonths > 0, "termMonths must be positive")
{
	immutable r = (annualRatePct / 100.0) / 12.0;
	immutable pmt = monthlyPayment(principal, annualRatePct, termMonths);
	auto rows = new AmortRow[](termMonths);
	double balance = principal;
	foreach (i; 0 .. termMonths)
	{
		immutable interest = balance * r;
		double principalPart = pmt - interest;
		double payment = pmt;
		// Last period: clear whatever is left so the balance closes at zero.
		if (i == termMonths - 1)
		{
			principalPart = balance;
			payment = interest + principalPart;
		}
		balance -= principalPart;
		if (balance < 0.0) balance = 0.0;
		rows[i] = AmortRow(cast(int)(i + 1), payment, interest, principalPart, balance);
	}
	return rows;
}

/++
	Total interest paid over the full term of a fully-amortizing loan.

	Computed from the schedule so it reflects the same rounding as
	`amortizationSchedule`.

	Returns: lifetime interest (total paid minus principal), never negative.
+/
double totalInterest(double principal, double annualRatePct, int termMonths) @safe pure
in (principal >= 0, "principal must be non-negative")
in (termMonths > 0, "termMonths must be positive")
{
	double sum = 0.0;
	foreach (row; amortizationSchedule(principal, annualRatePct, termMonths))
		sum += row.interest;
	return sum < 0.0 ? 0.0 : sum;
}

/++
	Principal still owed after exactly `paymentsMade` scheduled payments.

	Uses the closed-form balance of a level-payment loan:
	`B_k = P·(1+r)^k − pmt·((1+r)^k − 1)/r`.

	Params:
		principal = original loan amount.
		annualRatePct = nominal annual interest rate, in percent.
		termMonths = amortization term in months.
		paymentsMade = number of scheduled payments already made (0 .. termMonths).

	Returns: the outstanding balance, clamped to `[0, principal]`. At
	         `paymentsMade == 0` it is the full principal; at `termMonths` it is 0.
+/
double remainingBalance(double principal, double annualRatePct, int termMonths,
                        int paymentsMade) @safe pure
in (principal >= 0, "principal must be non-negative")
in (termMonths > 0, "termMonths must be positive")
in (paymentsMade >= 0, "paymentsMade must be non-negative")
{
	if (paymentsMade <= 0) return principal;
	if (paymentsMade >= termMonths) return 0.0;
	immutable r = (annualRatePct / 100.0) / 12.0;
	if (r == 0.0)
	{
		immutable perMonth = principal / termMonths;
		immutable bal = principal - perMonth * paymentsMade;
		return bal < 0.0 ? 0.0 : bal;
	}
	immutable pmt = monthlyPayment(principal, annualRatePct, termMonths);
	immutable growth = pow(1.0 + r, paymentsMade);
	immutable bal = principal * growth - pmt * (growth - 1.0) / r;
	if (bal < 0.0) return 0.0;
	if (bal > principal) return principal;
	return bal;
}

/++
	Retire a loan faster by adding a fixed extra amount to every payment.

	Simulates the loan month by month at the scheduled `monthlyPayment` plus
	`extraMonthly`, stopping when the balance reaches zero. Answers the two
	questions borrowers ask about prepayment: how many months it now takes and
	how much interest that saves.

	Params:
		principal = loan amount.
		annualRatePct = nominal annual interest rate, in percent.
		termMonths = original amortization term in months.
		extraMonthly = additional principal paid each month (>= 0).

	Returns: a `PayoffResult` with the accelerated month count and interest.
	         An `extraMonthly` of 0 reproduces the original term.
+/
PayoffResult payoffWithExtra(double principal, double annualRatePct, int termMonths,
                             double extraMonthly) @safe pure
in (principal >= 0, "principal must be non-negative")
in (termMonths > 0, "termMonths must be positive")
in (extraMonthly >= 0, "extraMonthly must be non-negative")
{
	immutable r = (annualRatePct / 100.0) / 12.0;
	immutable basePmt = monthlyPayment(principal, annualRatePct, termMonths);
	immutable pmt = basePmt + extraMonthly;
	double balance = principal;
	double interestPaid = 0.0;
	double paid = 0.0;
	int months = 0;
	// Bound the loop by the original term: extra payments can only shorten it.
	foreach (_; 0 .. termMonths)
	{
		if (balance <= 0.0) break;
		immutable interest = balance * r;
		double principalPart = pmt - interest;
		double thisPayment = pmt;
		if (principalPart >= balance)
		{
			principalPart = balance;
			thisPayment = interest + principalPart;
		}
		balance -= principalPart;
		if (balance < 0.0) balance = 0.0;
		interestPaid += interest;
		paid += thisPayment;
		++months;
	}
	return PayoffResult(months, interestPaid, paid);
}

// -------------------------------------------------------------------------
// Unit tests — run with `dub test`.
// -------------------------------------------------------------------------

/// Small helper so float comparisons in tests read cleanly.
private bool approx(double a, double b, double tol = 1e-2) @safe pure nothrow @nogc
{
	immutable d = a - b;
	return (d < 0 ? -d : d) <= tol;
}

@safe unittest
{
	// Worked examples from the amortization table (payments rounded to cents).
	assert(approx(monthlyPayment(30_000, 6.0, 60), 579.98, 0.01), "auto 30k/6%/5yr");
	assert(approx(monthlyPayment(15_000, 9.0, 36), 477.00, 0.01), "personal 15k/9%/3yr");
	assert(approx(monthlyPayment(300_000, 6.5, 360), 1896.20, 0.01), "mortgage 300k/6.5%/30yr");
	assert(approx(monthlyPayment(400_000, 7.0, 360), 2661.21, 0.01), "mortgage 400k/7%/30yr");
	assert(approx(monthlyPayment(250_000, 5.5, 180), 2042.71, 0.01), "mortgage 250k/5.5%/15yr");
	assert(approx(monthlyPayment(45_000, 5.0, 72), 724.72, 0.01), "auto 45k/5%/6yr");
}

@safe unittest
{
	// Zero-rate loan degrades to straight-line amortization.
	assert(approx(monthlyPayment(120_000, 0.0, 360), 333.333, 1e-2));
}

@safe unittest
{
	// Total interest matches the worked-examples table (within rounding).
	assert(approx(totalInterest(30_000, 6.0, 60), 4799.04, 1.0), "auto interest");
	assert(approx(totalInterest(300_000, 6.5, 360), 382_633.47, 5.0), "mortgage interest");
	assert(approx(totalInterest(45_000, 5.0, 72), 7179.98, 1.0), "auto 45k interest");
	// Zero-rate loan pays no interest at all.
	assert(approx(totalInterest(120_000, 0.0, 360), 0.0, 1e-6));
}

@safe unittest
{
	// The schedule closes exactly on zero and has one row per payment.
	auto sched = amortizationSchedule(300_000, 6.5, 360);
	assert(sched.length == 360);
	assert(sched[0].period == 1 && sched[$ - 1].period == 360);
	assert(sched[$ - 1].remainingBalance == 0.0, "final balance must be zero");
	// First payment on the 300k / 6.5% mortgage: interest = 300000*0.065/12 = 1625.
	assert(approx(sched[0].interest, 1625.00, 1e-2), "first-period interest");
	assert(approx(sched[0].principal, 271.20, 0.05), "first-period principal");
	assert(approx(sched[0].remainingBalance, 299_728.80, 0.1), "first-period balance");
	// Every row's split sums to that row's payment.
	foreach (row; sched)
		assert(approx(row.interest + row.principal, row.payment, 1e-6));
}

@safe unittest
{
	// remainingBalance agrees with the per-period balances in the worked table.
	assert(approx(remainingBalance(300_000, 6.5, 360, 0), 300_000, 1e-9), "at origination");
	assert(approx(remainingBalance(300_000, 6.5, 360, 1), 299_728.80, 0.1), "after 1");
	assert(approx(remainingBalance(300_000, 6.5, 360, 12), 296_646.82, 0.5), "after 12");
	assert(approx(remainingBalance(300_000, 6.5, 360, 180), 217_677.42, 1.0), "after 180");
	assert(approx(remainingBalance(300_000, 6.5, 360, 360), 0.0, 1e-6), "fully paid");
	// Closed form agrees with walking the schedule.
	auto sched = amortizationSchedule(300_000, 6.5, 360);
	assert(approx(remainingBalance(300_000, 6.5, 360, 60), sched[59].remainingBalance, 1e-2));
	// Zero-rate: straight-line balance.
	assert(approx(remainingBalance(120_000, 0.0, 360, 120), 120_000.0 - 333.333 * 120, 1e-1));
}

@safe unittest
{
	// Extra payments shorten the term and cut lifetime interest.
	immutable base = payoffWithExtra(300_000, 6.5, 360, 0.0);
	assert(base.months == 360, "zero extra reproduces the full term");
	assert(approx(base.totalInterest, totalInterest(300_000, 6.5, 360), 1.0));

	immutable fast = payoffWithExtra(300_000, 6.5, 360, 200.0);
	assert(fast.months < base.months, "extra principal retires the loan sooner");
	assert(fast.totalInterest < base.totalInterest, "and saves interest");
	// Sanity: total paid is principal plus the interest actually paid.
	assert(approx(fast.totalPaid, 300_000 + fast.totalInterest, 1e-2));
}
